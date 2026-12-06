# frozen_string_literal: true

require 'socket'
require 'terminal_image'

RSpec.describe 'URL downloads' do
  def with_responses(*responses)
    TCPServer.open('127.0.0.1', 0) do |server|
      worker = Thread.new do
        responses.each { |response| respond(server) { |socket| socket.write(response) } }
      rescue Errno::ECONNRESET, Errno::EPIPE
        # The client can close the connection while rejecting the response.
      end

      begin
        yield "http://127.0.0.1:#{server.addr[1]}/sample.png"
      ensure
        worker.kill.join
      end
    end
  end

  def with_slow_response(redirect:)
    TCPServer.open('127.0.0.1', 0) do |server|
      worker = Thread.new do
        if redirect
          respond(server) do |socket|
            socket.write("HTTP/1.1 302 Found\r\nLocation: /redirected.png\r\nContent-Length: 0\r\n\r\n")
          end
        end
        respond(server) do |socket|
          if redirect
            socket.write("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n100\r\nx")
            IO.select([socket], nil, nil, 2) && socket.eof?
          else
            send_chunks(socket)
          end
        end
      end

      begin
        yield "http://127.0.0.1:#{server.addr[1]}/sample.png", worker
      ensure
        worker.kill.join
      end
    end
  end

  def respond(server)
    socket = server.accept
    socket.each_line { |line| break if line == "\r\n" }
    yield socket
  ensure
    socket&.close
  end

  def send_chunks(socket)
    socket.write("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n")
    40.times do
      socket.write("1\r\nx\r\n")
      return socket.eof? if IO.select([socket], nil, nil, 0.05)
    end
    socket.write("0\r\n\r\n")
    false
  rescue Errno::ECONNRESET, Errno::EPIPE
    true
  end

  { show_url: :show, encode_url: :encode }.each do |method, renderer|
    it "rejects oversized response headers before reading the body or rendering from #{method}" do
      headers = Array.new(128) { |index| "X-Test-#{index}: #{'x' * 8192}\r\n" }.join
      response = "HTTP/1.1 200 OK\r\nContent-Length: 0\r\n#{headers}\r\n"
      expect(TerminalImage::URLDownload).not_to receive(:write_body)
      expect(TerminalImage).not_to receive(renderer)

      with_responses(response) do |url|
        expect { TerminalImage.public_send(method, url, download_timeout: 5) }
          .to raise_error(Net::HTTPBadResponse, /response header too large/)
      end
    end

    it "downloads an image after an HTTP redirect from #{method}" do
      image = File.binread('spec/files/sample.png')
      redirect = "HTTP/1.1 302 Found\r\nLocation: /redirected.png\r\nContent-Length: 0\r\n\r\n"
      response = "HTTP/1.1 200 OK\r\nContent-Length: #{image.bytesize}\r\n\r\n#{image}"
      expect(TerminalImage).to receive(renderer) { |file, **| expect(file.read).to eq(image) }

      with_responses(redirect, response) do |url|
        TerminalImage.public_send(method, url, download_timeout: 5)
      end
    end

    scenario = method == :encode_url ? 'a stalled partial chunk after a redirect' : 'a stream of slow chunks'
    it "raises a timeout and cleans up #{scenario} from #{method}" do
      Dir.mktmpdir do |directory|
        allow(Tempfile).to receive(:create).and_wrap_original do |create, &block|
          create.call('image', directory, &block)
        end
        expect(TerminalImage).not_to receive(renderer)

        with_slow_response(redirect: method == :encode_url) do |url, worker|
          expect { TerminalImage.public_send(method, url, sixel: false, download_timeout: 0.5) }
            .to raise_error(Timeout::Error)
          expect(worker.join(2)).to eq(worker)
          expect(worker.value).to be(true)
          expect(Dir.children(directory)).to be_empty
        end
      end
    end
  end

  it 'closes the HTTPS proxy connection when the CONNECT response stalls' do
    TCPServer.open('127.0.0.1', 0) do |server|
      allow(ENV).to receive(:[]).and_call_original
      allow(ENV).to receive(:[]).with('https_proxy').and_return("http://127.0.0.1:#{server.addr[1]}")
      allow(ENV).to receive(:[]).with('no_proxy').and_return('')
      worker = Thread.new { respond(server) { |socket| IO.select([socket], nil, nil, 2) && socket.eof? } }

      begin
        expect { TerminalImage.encode_url('https://192.0.2.1/sample.png', download_timeout: 0.5) }
          .to raise_error(Timeout::Error)
        expect(worker.join(2)).to eq(worker)
        expect(worker.value).to be(true)
      ensure
        worker.kill.join
      end
    end
  end

  it 'requires a finite positive deadline' do
    [nil, 0, -1, Float::INFINITY, Float::NAN, '1'].each do |seconds|
      expect { TerminalImage.encode_url('http://example.com/sample.png', download_timeout: seconds) }
        .to raise_error(ArgumentError, /finite positive number/)
    end
  end
end
