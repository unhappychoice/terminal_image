# frozen_string_literal: true

require 'socket'
require 'terminal_image'

RSpec.describe 'URL download deadlines' do
  def with_slow_response(redirect:)
    TCPServer.open('127.0.0.1', 0) do |server|
      worker = Thread.new do
        if redirect
          respond(server) do |socket|
            socket.write("HTTP/1.1 302 Found\r\nLocation: /redirected.png\r\nContent-Length: 0\r\n\r\n")
          end
        end
        respond(server) { |socket| send_chunks(socket) }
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
    it "raises a timeout and cleans up a slow download from #{method}" do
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

  it 'requires a finite positive deadline' do
    [nil, 0, -1, Float::INFINITY, Float::NAN, '1'].each do |seconds|
      expect { TerminalImage.encode_url('http://example.com/sample.png', download_timeout: seconds) }
        .to raise_error(ArgumentError, /finite positive number/)
    end
  end
end
