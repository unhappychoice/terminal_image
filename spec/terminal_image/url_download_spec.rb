# frozen_string_literal: true

require 'io/wait'
require 'socket'
require 'terminal_image'

RSpec.describe 'URL downloads' do
  def with_responses(*responses)
    TCPServer.open('127.0.0.1', 0) do |server|
      worker = Thread.new do
        responses.each do |response|
          respond(server) { |socket| socket.write(response) }
        end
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

  def read_request(socket)
    request = socket.gets
    socket.each_line { |line| break if line == "\r\n" } if request
    request
  end

  def with_slow_response(redirect:)
    TCPServer.open('127.0.0.1', 0) do |server|
      worker = Thread.new do
        respond(server) do |socket|
          if redirect
            socket.write("HTTP/1.1 302 Found\r\nLocation: /redirected.png\r\nContent-Length: 0\r\n\r\n")
            expect(read_request(socket)).to eq("GET /redirected.png HTTP/1.1\r\n")
            socket.write("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n100\r\nx")
            socket.wait_readable(2) && socket.eof?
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
    request = read_request(socket)
    yield socket, request
  ensure
    socket&.close
  end

  def send_image(socket, image)
    socket.write("HTTP/1.1 200 OK\r\nContent-Length: #{image.bytesize}\r\n\r\n")
    socket.write(image)
  end

  def with_keep_alive_redirect(body, final_response)
    TCPServer.open('127.0.0.1', 0) do |server|
      worker = Thread.new do
        respond(server) do |socket|
          socket.write("HTTP/1.1 302 Found\r\nLocation: /final.png\r\nContent-Length: #{body.bytesize}\r\n\r\n")
          socket.write(body)
          expect(read_request(socket)).to eq("GET /final.png HTTP/1.1\r\n")
          socket.write(final_response)
          socket.wait_readable(2) && socket.eof?
        end
      end

      begin
        yield "http://127.0.0.1:#{server.addr[1]}/sample.png"
        expect(worker.join(3)).to eq(worker)
        expect(worker.value).to be(true)
      ensure
        worker.kill.join
      end
    end
  end

  def expect_image_download(server, image)
    body = StringIO.new
    TerminalImage::URLDownload.write("http://127.0.0.1:#{server.addr[1]}/sample.png", body, timeout: 2)
    expect(body.string.b).to eq(image)
  end

  def with_wrapped_port
    TCPServer.open('127.0.0.1', 0) do |server|
      yield server.addr[1] + 65_536
      expect(server.wait_readable(0)).to be_nil
    end
  end

  it 'rejects an empty hostname before connecting to a local listener' do
    TCPServer.open('127.0.0.1', 0) do |server|
      url = "http://:#{server.addr[1]}/sample.png?signature=private"
      expect { TerminalImage::URLDownload.write(url, StringIO.new, timeout: 2) }
        .to raise_error(ArgumentError, 'Missing HTTP hostname')
      expect(server.wait_readable(0)).to be_nil
    end
  end

  it 'rejects a redirect with an empty hostname before connecting to a local listener' do
    TCPServer.open('127.0.0.1', 0) do |server|
      target = "http://:#{server.addr[1]}/sample.png?signature=private"
      with_responses("HTTP/1.1 302 Found\r\nLocation: #{target}\r\nContent-Length: 0\r\n\r\n") do |url|
        expect { TerminalImage::URLDownload.write(url, StringIO.new, timeout: 2) }
          .to raise_error(ArgumentError, 'Missing HTTP hostname')
      end
      expect(server.wait_readable(0)).to be_nil
    end
  end

  it 'rejects an initial URL before connecting to the truncated port' do
    with_wrapped_port do |port|
      url = "http://127.0.0.1:#{port}/sample.png?signature=private"
      expect { TerminalImage::URLDownload.write(url, StringIO.new, timeout: 2) }
        .to raise_error(ArgumentError, 'Invalid HTTP port')
    end
  end

  it 'rejects a redirect before connecting to the truncated port' do
    with_wrapped_port do |port|
      target = "http://127.0.0.1:#{port}/sample.png?signature=private"
      with_responses("HTTP/1.1 302 Found\r\nLocation: #{target}\r\nContent-Length: 0\r\n\r\n") do |url|
        expect { TerminalImage::URLDownload.write(url, StringIO.new, timeout: 2) }
          .to raise_error(ArgumentError, 'Invalid HTTP port')
      end
    end
  end

  it 'rejects a proxy before connecting to the truncated port without exposing credentials' do
    with_wrapped_port do |port|
      allow(ENV).to receive(:[]).and_call_original
      allow(ENV).to receive(:[]).with('https_proxy').and_return("http://user:secret@127.0.0.1:#{port}")
      allow(ENV).to receive(:[]).with('no_proxy').and_return('')
      expect { TerminalImage::URLDownload.write('https://192.0.2.1/sample.png', StringIO.new, timeout: 2) }
        .to raise_error(ArgumentError, 'Invalid HTTP proxy port')
    end
  end

  [0, 65_536].each do |port|
    it "rejects port #{port}" do
      expect { TerminalImage::URLDownload.write("http://127.0.0.1:#{port}/sample.png", StringIO.new, timeout: 2) }
        .to raise_error(ArgumentError, 'Invalid HTTP port')
    end
  end

  it 'requests different queries on one connection' do
    image = File.binread('spec/files/sample.png')
    TCPServer.open('127.0.0.1', 0) do |server|
      worker = Thread.new do
        respond(server) do |socket, first_request|
          socket.write("HTTP/1.1 302 Found\r\nLocation: /sample.png?size=small\r\nContent-Length: 4\r\n" \
                       "Connection: keep-alive\r\n\r\nskip")
          final_request = read_request(socket)
          send_image(socket, image) if final_request
          [first_request, final_request]
        end
      end

      begin
        expect_image_download(server, image)
        expect(worker.value).to eq(["GET /sample.png HTTP/1.1\r\n", "GET /sample.png?size=small HTTP/1.1\r\n"])
      ensure
        worker.kill.join
      end
    end
  end

  %i[closed_connection different_origin].each do |scenario|
    it "opens a new connection after a redirect with #{scenario.to_s.tr('_', ' ')}" do
      image = File.binread('spec/files/sample.png')
      TCPServer.open('127.0.0.1', 0) do |server|
        TCPServer.open('127.0.0.1', 0) do |other_server|
          destination = scenario == :different_origin ? other_server : server
          path = destination == server ? '/final.png' : '/sample.png'
          location = "http://127.0.0.1:#{destination.addr[1]}#{path}"
          connection = destination == server ? 'close' : 'keep-alive'
          worker = Thread.new do
            respond(server) do |socket|
              socket.write("HTTP/1.1 302 Found\r\nLocation: #{location}\r\nContent-Length: 10\r\n" \
                           "Connection: #{connection}\r\n\r\nx")
              socket.eof?
            end
            respond(destination) do |socket, request|
              send_image(socket, image)
              request
            end
          end

          begin
            expect_image_download(server, image)
            expect(worker.value).to eq("GET #{path} HTTP/1.1\r\n")
          ensure
            worker.kill.join
          end
        end
      end
    end
  end

  it 'raises the HTTP status error when the error response body stalls' do
    TCPServer.open('127.0.0.1', 0) do |server|
      worker = Thread.new do
        respond(server) do |socket|
          socket.write("HTTP/1.1 404 Not Found\r\nContent-Length: 1\r\n\r\n")
          socket.eof?
        end
      end

      begin
        url = "http://127.0.0.1:#{server.addr[1]}/sample.png"
        expect { TerminalImage::URLDownload.write(url, StringIO.new, timeout: 0.5) }
          .to raise_error(Net::HTTPClientException) { |error| expect(error.response.code).to eq('404') }
        expect(worker.join(2)).to eq(worker)
        expect(worker.value).to be(true)
      ensure
        worker.kill.join
      end
    end
  end

  it 'rejects an oversized declared body before switching connections' do
    with_responses('') do |destination|
      length = TerminalImage::URLDownload::MAX_BYTES + 1
      redirect = "HTTP/1.1 302 Found\r\nLocation: #{destination}\r\nContent-Length: #{length}\r\n\r\n"
      with_responses(redirect) do |url|
        expect { TerminalImage::URLDownload.write(url, StringIO.new, timeout: 2) }
          .to raise_error(TerminalImage::ImageTooLarge, /byte limit/)
      end
    end
  end

  it 'does not charge a skipped closing redirect body against the byte budget' do
    stub_const('TerminalImage::URLDownload::MAX_BYTES', 4)
    redirect = "HTTP/1.1 302 Found\r\nLocation: /final.png\r\nConnection: close\r\nContent-Length: 4\r\n\r\nskip"
    response = "HTTP/1.1 200 OK\r\nContent-Length: 4\r\n\r\nxxxx"

    with_responses(redirect, response) do |url|
      file = StringIO.new
      TerminalImage::URLDownload.write(url, file, timeout: 2)
      expect(file.string).to eq('xxxx')
    end
  end

  it 'skips a redirect larger than the remaining budget after draining a reusable redirect' do
    stub_const('TerminalImage::URLDownload::MAX_BYTES', 5)
    with_responses("HTTP/1.1 200 OK\r\nContent-Length: 4\r\n\r\ndata") do |destination|
      redirect = "HTTP/1.1 302 Found\r\nLocation: #{destination}\r\nContent-Length: 5\r\n\r\n"
      with_keep_alive_redirect('x', redirect) do |url|
        file = StringIO.new
        TerminalImage::URLDownload.write(url, file, timeout: 2)
        expect(file.string).to eq('data')
      end
    end
  end

  def send_chunks(socket)
    socket.write("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n")
    40.times do
      socket.write("1\r\nx\r\n")
      return socket.eof? if socket.wait_readable(0.05)
    end
    socket.write("0\r\n\r\n")
    false
  rescue Errno::ECONNRESET, Errno::EPIPE
    true
  end

  def chunked_image_response(extension: '', trailer: '')
    image = File.binread('spec/files/sample.png')
    chunks = [image.byteslice(0, 1), image.byteslice(1..)].map do |part|
      "#{part.bytesize.to_s(16)}#{extension}\r\n#{part}\r\n"
    end
    "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n#{chunks.join}0\r\n#{trailer}"
  end

  { show_url: :show, encode_url: :encode }.each do |method, renderer|
    it "renders at the shared byte limit on a reused connection from #{method}" do
      image = File.binread('spec/files/sample.png')
      body = 'x' * (TerminalImage::URLDownload::MAX_BYTES - image.bytesize)
      response = "HTTP/1.1 200 OK\r\nContent-Length: #{image.bytesize}\r\n\r\n#{image}"
      expect(TerminalImage).to receive(renderer) { |file, **| expect(file.read).to eq(image) }

      with_keep_alive_redirect(body, response) do |url|
        TerminalImage.public_send(method, url, download_timeout: 5)
      end
    end

    {
      'declared' => "Content-Length: 4\r\n\r\n",
      'chunked' => "Transfer-Encoding: chunked\r\n\r\n4\r\nxxxx"
    }.each do |framing, response|
      it "closes the connection when a #{framing} response exceeds the shared byte limit from #{method}" do
        body = 'x' * (TerminalImage::URLDownload::MAX_BYTES - 3)
        expect(TerminalImage).not_to receive(renderer)

        with_keep_alive_redirect(body, "HTTP/1.1 200 OK\r\n#{response}") do |url|
          expect { TerminalImage.public_send(method, url, download_timeout: 5) }
            .to raise_error(TerminalImage::ImageTooLarge, /byte limit/)
        end
      end
    end

    it "renders a chunked image with extensions and trailers from #{method}" do
      image = File.binread('spec/files/sample.png')
      response = chunked_image_response(extension: ';test=yes', trailer: "X-Test: yes\r\n\r\n")
      expect(TerminalImage).to receive(renderer) { |file, **| expect(file.read).to eq(image) }

      with_responses(response) { |url| TerminalImage.public_send(method, url) }
    end

    it "rejects a single oversized trailer line below the framing budget before rendering from #{method}" do
      response = chunked_image_response(trailer: "X-Test: #{'x' * (2 * 1024 * 1024)}\r\n\r\n")
      expect(TerminalImage).not_to receive(renderer)

      with_responses(response) do |url|
        expect { TerminalImage.public_send(method, url) }
          .to raise_error(Net::HTTPBadResponse, 'response line too long')
      end
    end

    {
      extensions: { extension: ";test=#{'x' * 64}" },
      trailers: { trailer: "X-Test: #{'x' * 64}\r\n" * 2 },
      'extensions and trailers' => { extension: ";test=#{'x' * 20}", trailer: "X-Test: #{'x' * 64}\r\n" }
    }.each do |framing, options|
      it "closes the connection without rendering when #{framing} exceed the framing budget from #{method}" do
        stub_const('TerminalImage::URLDownload::HTTP::MAX_CHUNK_FRAMING_BYTES', 128)
        expect(TerminalImage).not_to receive(renderer)

        TCPServer.open('127.0.0.1', 0) do |server|
          worker = Thread.new do
            respond(server) do |socket|
              socket.write(chunked_image_response(**options))
              socket.wait_readable(2) && socket.eof?
            end
          rescue Errno::ECONNRESET, Errno::EPIPE
            true
          end

          begin
            url = "http://127.0.0.1:#{server.addr[1]}/sample.png"
            expect { TerminalImage.public_send(method, url, download_timeout: 2) }
              .to raise_error(TerminalImage::ImageTooLarge, /chunk framing/)
            expect(worker.value).to be(true)
          ensure
            worker.kill.join
          end
        end
      end
    end

    it "rejects out-of-range timeouts before starting a timer or connecting from #{method}" do
      expect(Timeout).not_to receive(:timeout)
      expect(TerminalImage::URLDownload.const_get(:HTTP)).not_to receive(:start)

      [10**400, Float::MAX, 2**31].each do |seconds|
        expect { TerminalImage.public_send(method, 'http://example.com/sample.png', download_timeout: seconds) }
          .to raise_error(ArgumentError, /download_timeout/)
      end
    end

    it "uses the remaining download time for each connection and renders from #{method}" do
      now = 100
      allow(Process).to receive(:clock_gettime).and_call_original
      allow(Process).to receive(:clock_gettime).with(Process::CLOCK_MONOTONIC) { now }
      read_timeouts = []
      http_class = TerminalImage::URLDownload.const_get(:HTTP)
      allow(http_class).to receive(:start).and_wrap_original do |start, *args, &block|
        start.call(*args) do |http|
          read_timeouts << http.read_timeout
          block.call(http).tap { now += 15 }
        end
      end

      path = 'spec/files/sample.png'
      image = File.binread(path)
      redirect = "HTTP/1.1 302 Found\r\nLocation: /final.png\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
      response = "HTTP/1.1 200 OK\r\nContent-Length: #{image.bytesize}\r\n\r\n#{image}"
      preview = File.open(path, 'rb') { |file| TerminalImage.encode(file, sixel: false) }

      with_responses(redirect, response) do |url|
        render = -> { TerminalImage.public_send(method, url, sixel: false, download_timeout: 90) }
        if method == :show_url
          expect(&render).to output("#{preview}\n").to_stdout
        else
          expect(render.call).to eq(preview)
        end
      end
      expect(read_timeouts).to eq([90, 75])
    end

    it "enforces the same deadline across redirect connections from #{method}" do
      now = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      allow(Process).to receive(:clock_gettime).and_call_original
      allow(Process).to receive(:clock_gettime).with(Process::CLOCK_MONOTONIC) { now }
      http_class = TerminalImage::URLDownload.const_get(:HTTP)
      expect(http_class).to receive(:start).twice.and_wrap_original do |start, *args, &block|
        start.call(*args, &block).tap { now += 30 }
      end
      expect(TerminalImage).not_to receive(renderer)

      with_responses("HTTP/1.1 200 OK\r\nContent-Length: 0\r\n\r\n") do |destination|
        redirect = "HTTP/1.1 302 Found\r\nLocation: #{destination}\r\nContent-Length: 0\r\n\r\n"
        with_responses(redirect) do |url|
          expect { TerminalImage.public_send(method, url, download_timeout: 30) }
            .to raise_error(Timeout::Error, 'execution expired')
        end
      end
    end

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
      redirect = "HTTP/1.1 302 Found\r\nLocation: /redirected.png\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
      response = "HTTP/1.1 200 OK\r\nContent-Length: #{image.bytesize}\r\n\r\n#{image}"
      expect(TerminalImage).to receive(renderer) { |file, **| expect(file.read).to eq(image) }

      with_responses(redirect, response) do |url|
        TerminalImage.public_send(method, url, download_timeout: 5.5)
      end
    end

    scenario = method == :encode_url ? 'a stalled partial chunk on a reused connection' : 'a stream of slow chunks'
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
      worker = Thread.new { respond(server) { |socket| socket.wait_readable(2) && socket.eof? } }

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
