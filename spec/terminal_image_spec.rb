# frozen_string_literal: true

require 'io/wait'
require 'open3'
require 'socket'
require 'terminal_image'
require 'stringio'

RSpec.describe TerminalImage do # rubocop:disable Metrics/BlockLength
  let(:download_http) { TerminalImage::URLDownload.const_get(:HTTP) }

  it 'has a version number' do
    expect(TerminalImage::VERSION).not_to be nil
  end

  before do
    allow(ENV).to receive(:[]).and_call_original
    %w[TERM TMUX STY].each { |key| allow(ENV).to receive(:[]).with(key).and_return(nil) }
  end

  it 'passes pixel bounds and the output mode to the selected backend' do
    size = [12, 4]
    bounds = [96, 64]
    source = StringIO.new('source image')
    prepared = StringIO.new('prepared image')
    backend = double('selected backend')
    expect(TerminalImage::PreviewSize).to receive(:pixel_bounds).with(size).twice.and_return(bounds)
    expect(described_class).to receive(:select_native_backend).with(anything, sixel: nil).twice.and_return(backend)
    expect(backend).to receive(:prepare).with(source, bounds, retain_output: true)
                                        .ordered.and_yield(prepared, :render_option)
    expect(backend).to receive(:encode).with(prepared, :render_option).ordered.and_return('encoded image')
    expect(backend).to receive(:prepare).with(source, bounds, retain_output: false)
                                        .ordered.and_yield(prepared, :render_option)
    expect(backend).to receive(:show).with(prepared, anything, :render_option).ordered do |_, output|
      output.write('streamed image')
    end

    expect(described_class.encode(source, size: size)).to eq('encoded image')
    expect { described_class.show(source, size: size) }.to output('streamed image').to_stdout
  end

  shared_context 'with an img2sixel reference' do
    let(:sixel_output) do
      output, status = Open3.capture2('img2sixel', '-S', stdin_data: File.binread(file.path), binmode: true)
      expect(status).to be_success
      expect(output).to match(/\A\ePq"1;1;150;150[^\e]+\e\\\z/)
      output
    end
  end

  shared_context 'with direct Kitty' do
    let(:sixel_converter) { '/usr/bin/img2sixel' }
    let(:png_path) { 'spec/files/sample.png' }
    let(:kitty_encoding) { File.open(png_path, 'rb') { |image| TerminalImage::KittyEncoder.encode(image) } }

    before do
      allow(ENV).to receive(:fetch).and_call_original
      allow(ENV).to receive(:fetch).with('TERM_PROGRAM', nil).and_return(nil)
      allow(ENV).to receive(:[]).with('TERM').and_return('xterm-kitty')
      allow(TerminalImage::Renderer).to receive(:which).with('img2sixel').and_return(sixel_converter)
    end
  end

  shared_context 'with an image URL' do
    let(:url) { 'http://example.com/sample.png' }
    let(:image) { File.binread('spec/files/sample.png') }
    let(:http) { download_http.new('example.com', 80, nil) }
    let(:response) { Net::HTTPOK.new('1.1', '200', 'OK') }

    around do |example|
      Dir.mktmpdir do |directory|
        @download_directory = directory
        example.run
      end
    end

    before do
      allow(ENV).to receive(:[]).and_call_original
      allow(ENV).to receive(:[]).with('http_proxy').and_return('')
      allow(ENV).to receive(:[]).with('https_proxy').and_return('')
      allow(download_http).to receive(:start)
        .with('example.com', 80, nil, use_ssl: false, max_retries: 0, download_deadline: a_kind_of(Numeric))
        .and_yield(http)
      allow(http).to receive(:finish)
      allow(http).to receive(:request).and_yield(response).and_return(response)
      allow(response).to receive(:read_body)
        .and_yield(image.byteslice(0, 16)).and_yield(image.byteslice(16..))
      stub_const('TerminalImage::URLDownload::MAX_BYTES', image.bytesize)
      allow(Tempfile).to receive(:create).and_wrap_original do |create, &block|
        create.call('image', @download_directory, &block)
      end
    end

    after do
      expect(Dir.children(@download_directory)).to be_empty
    end
  end

  shared_examples 'bounded inline output' do
    include_context 'with an image URL'

    it 'rejects an 8 MiB regular file before processing any Base64 chunks' do
      Tempfile.create do |file|
        file.binmode
        file.write(image)
        file.truncate(8 * 1024 * 1024)
        expect(TerminalImage::Base64Payload).not_to receive(:each_chunk)

        expect { described_class.encode(file) }.to raise_error(TerminalImage::ImageTooLarge)
      end
    end

    it 'stops at the first oversized chunk when the file size is unavailable' do
      stub_const('TerminalImage::RetainedOutput::MAX_BYTES', 4095)
      File.open('images/sample.png', 'rb') do |input|
        allow(input).to receive(:stat).and_raise(Errno::EIO)
        expect(TerminalImage::Base64Payload).to receive(:each_chunk).and_call_original

        expect { described_class.encode(input) }.to raise_error(TerminalImage::ImageTooLarge)
        expect(input).not_to be_eof
      end
    end

    it 'streams the entire image even when the Base64 payload alone exceeds the limit' do
      stub_const('TerminalImage::RetainedOutput::MAX_BYTES', image.bytesize)

      expect { described_class.show_url(url) }.to output("#{expected}\n").to_stdout
    end

    it 'returns the complete framed output at the byte limit' do
      stub_const('TerminalImage::RetainedOutput::MAX_BYTES', expected.bytesize)

      expect(described_class.encode(StringIO.new(image))).to eq(expected)
      expect(described_class.encode_url(url)).to eq(expected)
    end

    it 'rejects one extra framing byte while still streaming the entire preview' do
      stub_const('TerminalImage::RetainedOutput::MAX_BYTES', expected.bytesize - 1)

      expect { described_class.encode(StringIO.new(image)) }.to raise_error(TerminalImage::ImageTooLarge)
      expect { described_class.encode_url(url) }.to raise_error(TerminalImage::ImageTooLarge)
      expect { described_class.show(StringIO.new(image)) }.to output("#{expected}\n").to_stdout
      expect { described_class.show_url(url) }.to output("#{expected}\n").to_stdout
    end
  end

  context 'with an iTerm2 output limit' do
    before { allow(ENV).to receive(:fetch).with('TERM_PROGRAM', nil).and_return('iTerm.app') }

    let(:expected) { "\e]1337;#{File.read('spec/files/sample_encoded_iterm')}\a" }

    include_examples 'bounded inline output'
  end

  context 'with a Kitty output limit' do
    include_examples 'bounded inline output'
    include_context 'with direct Kitty'

    let(:image) { File.binread(png_path).ljust(3073, 'a') }
    let(:expected) do
      "\e_Ga=T,f=100,t=d,q=2,m=1;#{Base64.strict_encode64(image.byteslice(0, 3072))}\e\\" \
        "\e_Gm=0;YQ==\e\\"
    end
  end

  context 'when the PNG source exceeds the Sixel raster limit' do
    let(:oversized_png) do
      stream = ChunkyPNG::Image.new(1, 1).to_datastream
      stream.header_chunk.width = 10_000
      stream.header_chunk.height = 5_001
      stream.to_blob
    end

    before do
      allow(ENV).to receive(:fetch).with('TERM_PROGRAM', nil).and_return(nil)
      allow(TerminalImage::Renderer).to receive(:which).with('img2sixel').and_return('/usr/bin/img2sixel')
      allow(TerminalImage::PreviewSize).to receive(:window_size).and_return([24, 80, 640, 384])
      expect(Process).not_to receive(:spawn)
    end

    [nil, [2, 1]].each do |size|
      %i[encode show].each do |method|
        it "rejects a local PNG in #{method} with size #{size.inspect} before starting img2sixel" do
          source = StringIO.new(oversized_png)
          source.pos = 8

          expect { described_class.public_send(method, source, size: size) }
            .to raise_error(TerminalImage::ImageTooLarge, /10000x5001/)
          expect(source.pos).to eq(8)
        end
      end

      context "with a URL and preview size #{size.inspect}" do
        include_context 'with an image URL'

        let(:image) { oversized_png }

        %i[encode_url show_url].each do |method|
          it "rejects the PNG in #{method} before starting img2sixel" do
            expect { described_class.public_send(method, url, size: size) }
              .to raise_error(TerminalImage::ImageTooLarge, /10000x5001/)
          end
        end
      end
    end
  end

  shared_context 'with ANSI fallback' do
    let(:ansi_encoder) { TerminalImage::AnsiEncoder }

    before do
      allow(ENV).to receive(:fetch).with('TERM_PROGRAM', nil).and_return(nil)
      allow(TerminalImage::Renderer).to receive(:which).with('img2sixel').and_return(nil)
      allow(ansi_encoder).to receive(:terminal_width).and_return(2)
    end
  end

  context 'with an oversized JPEG selected for Sixel' do
    include_context 'with an image URL'

    let(:url) { 'http://example.com/sample.jpg' }
    let(:image) do
      jpeg = File.binread('spec/files/sample.jpg')
      frame = jpeg.index("\xff\xc0".b)
      jpeg[frame + 5, 4] = [5001, 10_000].pack('n2')
      jpeg
    end

    before do
      allow(ENV).to receive(:fetch).and_call_original
      allow(ENV).to receive(:fetch).with('TERM_PROGRAM', nil).and_return(nil)
      allow(TerminalImage::Renderer).to receive(:which).with('img2sixel').and_return('img2sixel')
      allow(TerminalImage::PreviewSize).to receive(:window_size).and_return([24, 80, 640, 384])
      expect(Process).not_to receive(:spawn)
    end

    [nil, [1, 1]].each do |size|
      %i[encode show].each do |method|
        it "rejects a local JPEG for #{method} with size #{size.inspect} before starting img2sixel" do
          Tempfile.create do |file|
            file.binmode
            file.write(image)
            file.rewind

            expect { described_class.public_send(method, file, size: size) }
              .to raise_error(TerminalImage::ImageTooLarge, /10000x5001/)
          end
        end
      end

      %i[encode_url show_url].each do |method|
        it "rejects a downloaded JPEG for #{method} with size #{size.inspect} before starting img2sixel" do
          expect { described_class.public_send(method, url, size: size) }
            .to raise_error(TerminalImage::ImageTooLarge, /10000x5001/)
        end
      end
    end
  end

  shared_examples 'a bounded URL renderer' do |method, render_method|
    it 'downloads the image before passing it to the renderer' do
      expect(http).to receive(:request).with(have_attributes(path: '/sample.png'))
                                       .ordered.and_yield(response).and_return(response)
      expect(TerminalImage).to receive(render_method).with(an_instance_of(File), sixel: nil,
                                                                                 size: nil).ordered do |file|
        expect(file.read).to eq(image)
      end

      TerminalImage.public_send(method, url)
    end

    it 'accepts a preview size and a download deadline together' do
      expect(TerminalImage::URLDownload).to receive(:write).with(url, an_instance_of(File),
                                                                 timeout: 5).and_call_original
      expect(TerminalImage).to receive(render_method).with(an_instance_of(File), sixel: false, size: [40, 12])

      TerminalImage.public_send(method, url, sixel: false, size: [40, 12], download_timeout: 5)
    end

    it 'rejects a malformed URL before connecting without exposing credentials' do
      expect(download_http).not_to receive(:start)

      malformed_url = 'https://user:private-password@example.com/invalid path.png?token=private-token'
      expect { TerminalImage.public_send(method, malformed_url) }
        .to raise_error(URI::InvalidURIError, 'Invalid image URL') { |error| expect(error.cause).to be_nil }
    end

    it 'rejects a missing hostname before connecting' do
      expect(download_http).not_to receive(:start)

      expect { TerminalImage.public_send(method, 'http:/sample.png?signature=private') }
        .to raise_error(ArgumentError, 'Missing HTTP hostname')
    end

    it 'rejects a malformed redirect target without exposing its signature' do
      redirect = Net::HTTPFound.new('1.1', '302', 'Found')
      redirect['Location'] = '/invalid path.png?signature=private-signature'
      allow(redirect).to receive(:read_body)
      expect(http).to receive(:request).once.and_yield(redirect).and_return(redirect)

      expect { TerminalImage.public_send(method, url) }
        .to raise_error(URI::InvalidURIError, 'Invalid HTTP redirect target') { |error| expect(error.cause).to be_nil }
    end

    it 'rejects a redirect loop before requesting the first URL again' do
      first_redirect = Net::HTTPFound.new('1.1', '302', 'Found')
      first_redirect['Location'] = '/redirected.png'
      second_redirect = Net::HTTPFound.new('1.1', '302', 'Found')
      second_redirect['Location'] = url
      allow(first_redirect).to receive(:read_body)
      allow(second_redirect).to receive(:read_body)
      expect(http).to receive(:request).with(have_attributes(path: '/sample.png'))
                                       .once.ordered.and_yield(first_redirect).and_return(first_redirect)
      expect(http).to receive(:request).with(have_attributes(path: '/redirected.png'))
                                       .once.ordered.and_yield(second_redirect).and_return(second_redirect)

      expect { TerminalImage.public_send(method, url) }
        .to raise_error(ArgumentError, 'HTTP redirect loop').and output('').to_stdout
    end

    ['', '#original'].each do |fragment|
      it "rejects a redirect that #{fragment.empty? ? 'adds' : 'changes'} a fragment before a second GET" do
        redirect = Net::HTTPFound.new('1.1', '302', 'Found')
        redirect['Location'] = '#preview'
        allow(redirect).to receive(:read_body)
        expect(http).to receive(:request).with(have_attributes(path: '/sample.png'))
                                         .once.and_yield(redirect).and_return(redirect)

        expect { TerminalImage.public_send(method, "#{url}#{fragment}") }
          .to raise_error(ArgumentError, 'HTTP redirect loop').and output('').to_stdout
      end
    end

    it 'uses https_proxy and honors no_proxy for a redirect target' do
      allow(ENV).to receive(:[]).with('https_proxy').and_return('http://user:pass@proxy.example:8080')
      allow(ENV).to receive(:[]).with('no_proxy').and_return('direct.example')
      allow(IPSocket).to receive(:getaddress).with('proxied.example').and_return('192.0.2.1')
      allow(IPSocket).to receive(:getaddress).with('direct.example').and_return('192.0.2.2')
      redirect = Net::HTTPFound.new('1.1', '302', 'Found')
      redirect['Location'] = 'https://direct.example/final.png'
      allow(redirect).to receive(:read_body)
      allow(http).to receive(:request).with(have_attributes(path: '/sample.png'))
                                      .and_yield(redirect).and_return(redirect)

      expect(download_http).to receive(:start)
        .with('proxied.example', 443, 'proxy.example', 8080, 'user', 'pass',
              use_ssl: true, max_retries: 0, download_deadline: a_kind_of(Numeric))
        .ordered.and_yield(http)
      expect(download_http).to receive(:start)
        .with('direct.example', 443, nil, use_ssl: true, max_retries: 0, download_deadline: a_kind_of(Numeric))
        .ordered.and_yield(http)
      expect(TerminalImage).to receive(render_method).with(an_instance_of(File), sixel: nil, size: nil) do |file|
        expect(file.read).to eq(image)
      end

      TerminalImage.public_send(method, 'https://proxied.example/sample.png')
    end

    it 'reports malformed proxy configuration without exposing credentials' do
      allow(ENV).to receive(:[]).with('https_proxy').and_return('http://proxy-user:placeholder-secret@proxy host:3128')
      allow(ENV).to receive(:[]).with('no_proxy').and_return('')
      allow(IPSocket).to receive(:getaddress).with('proxied.example').and_return('192.0.2.1')
      expect(download_http).not_to receive(:start)

      expect { TerminalImage.public_send(method, 'https://proxied.example/sample.png') }
        .to raise_error(ArgumentError, 'Invalid HTTP proxy URL') { |error| expect(error.cause).to be_nil }
    end

    ['http:proxy.example:3128', 'http://user:secret@:3128?token=private'].each do |proxy|
      it "rejects a proxy with no hostname (#{proxy}) before connecting" do
        allow(ENV).to receive(:[]).with('https_proxy').and_return(proxy)
        allow(ENV).to receive(:[]).with('no_proxy').and_return('')
        allow(IPSocket).to receive(:getaddress).with('proxied.example').and_return('192.0.2.1')
        expect(download_http).not_to receive(:start)

        expect { TerminalImage.public_send(method, 'https://proxied.example/sample.png') }
          .to raise_error(ArgumentError, 'Missing HTTP hostname')
      end
    end

    it 'rejects unsupported proxy schemes before connecting' do
      allow(ENV).to receive(:[]).with('https_proxy').and_return('https://proxy.example:8080')
      allow(ENV).to receive(:[]).with('no_proxy').and_return('')
      allow(IPSocket).to receive(:getaddress).with('proxied.example').and_return('192.0.2.1')
      expect(download_http).not_to receive(:start)

      expect { TerminalImage.public_send(method, 'https://proxied.example/sample.png') }
        .to raise_error(ArgumentError, 'Expected an HTTP proxy URL')
    end

    it 'removes the temporary file when the download fails' do
      allow(http).to receive(:request).and_raise(IOError, 'download failed')
      expect { TerminalImage.public_send(method, url) }.to raise_error(IOError, 'download failed')
    end

    it 'rejects partial content even when the body matches Content-Length' do
      partial = Net::HTTPPartialContent.new('1.1', '206', 'Partial Content')
      partial['Content-Range'] = "bytes 0-23/#{image.bytesize}"
      partial['Content-Length'] = '24'
      allow(partial).to receive(:read_body).and_yield(image.byteslice(0, 24))
      allow(http).to receive(:request).and_yield(partial).and_return(partial)
      expect(TerminalImage).not_to receive(render_method)

      expect { TerminalImage.public_send(method, url) }
        .to raise_error(IOError, 'Image download returned HTTP 206 Partial Content')
    end

    it 'rejects an oversized Content-Length before reading the body' do
      response['Content-Length'] = (image.bytesize + 1).to_s
      expect(response).not_to receive(:read_body)
      expect(TerminalImage).not_to receive(render_method)

      expect { TerminalImage.public_send(method, url) }.to raise_error(TerminalImage::ImageTooLarge, /byte limit/)
    end

    it 'renders a complete fixed-length response' do
      response['Content-Length'] = image.bytesize.to_s
      expect(TerminalImage).to receive(render_method).with(an_instance_of(File), sixel: false, size: nil) do |file|
        expect(file.read).to eq(image)
      end

      TerminalImage.public_send(method, url, sixel: false)
    end

    it 'stops reading when chunks exceed the limit without a Content-Length' do
      response['Transfer-Encoding'] = 'chunked'
      allow(response).to receive(:read_body) do |&consume|
        consume.call(image)
        consume.call('a')
        raise 'Read beyond the byte limit'
      end
      expect(TerminalImage).not_to receive(render_method)

      expect { TerminalImage.public_send(method, url, sixel: true) }
        .to raise_error(TerminalImage::ImageTooLarge, /byte limit/)
    end

    it 'removes the temporary file when rendering fails' do
      allow(ENV).to receive(:fetch).with('TERM_PROGRAM', nil).and_return('iTerm.app')
      allow(FastImage).to receive(:size).and_raise(ArgumentError, 'rendering failed')
      expect { TerminalImage.public_send(method, url) }.to raise_error(ArgumentError, 'rendering failed')
    end
  end

  describe 'HTTP proxy authentication' do
    it 'percent-decodes both credentials and preserves literal plus signs in the Basic header' do
      allow(ENV).to receive(:[]).with('no_proxy').and_return('')
      allow(IPSocket).to receive(:getaddress).with('proxied.example').and_return('192.0.2.1')

      TCPServer.open('127.0.0.1', 0) do |server|
        allow(ENV).to receive(:[]).with('http_proxy')
                                  .and_return("http://us%65r+:p%40ss+@127.0.0.1:#{server.addr[1]}")
        peer = Thread.new do
          socket = server.accept
          headers = socket.each_line.take_while { |line| line != "\r\n" }
          socket.write("HTTP/1.1 200 OK\r\nContent-Length: 0\r\nConnection: close\r\n\r\n")
          headers
        ensure
          socket&.close
        end

        TerminalImage::URLDownload.write('http://proxied.example/sample.png', StringIO.new, timeout: 5)

        expect(peer.value).to include("Proxy-Authorization: Basic #{['user+:p@ss+'].pack('m0')}\r\n")
      ensure
        peer&.kill&.join
      end
    end
  end

  describe 'truncated fixed-length URL downloads' do
    %i[show_url encode_url].each do |method|
      it "raises a download error before rendering from #{method}" do
        expect(TerminalImage).not_to receive(method == :show_url ? :show : :encode)

        TCPServer.open('127.0.0.1', 0) do |server|
          peer = Thread.new do
            socket = server.accept
            socket.each_line { |line| break if line == "\r\n" }
            socket.write("HTTP/1.1 200 OK\r\nContent-Length: 20\r\nConnection: close\r\n\r\nabc")
          ensure
            socket&.close
          end
          url = "http://127.0.0.1:#{server.addr[1]}/sample.png"

          expect { TerminalImage.public_send(method, url) }
            .to raise_error(EOFError, 'Incomplete image download: received 3 of 20 bytes')
          peer.value
        ensure
          peer&.kill&.join
        end
      end
    end
  end

  shared_context 'with ANSI selected and a sixel converter available' do
    let(:ansi_output) do
      File.open('spec/files/sample.png', 'rb') { |image| TerminalImage::AnsiEncoder.encode(image, width: 30) }
    end

    before do
      allow(ENV).to receive(:fetch).with('TERM_PROGRAM', nil).and_return('Not a iTerm')
      allow(TerminalImage::Renderer).to receive(:which).with('img2sixel').and_return('/usr/bin/img2sixel')
      allow(TerminalImage::AnsiEncoder).to receive(:terminal_width).and_return(30)
    end
  end

  describe 'stalled chunked URL downloads' do
    { show_url: :show, encode_url: :encode }.each do |method, render_method|
      it "closes the connection and preserves ImageTooLarge from #{method}" do
        stub_const('TerminalImage::URLDownload::MAX_BYTES', 3)
        allow(download_http).to receive(:start).and_wrap_original do |start, *arguments, **options, &block|
          start.call(*arguments, **options, read_timeout: 0.5, &block)
        end
        expect(TerminalImage).not_to receive(render_method)

        TCPServer.open('127.0.0.1', 0) do |server|
          socket = nil
          peer = Thread.new do
            socket = server.accept
            socket.each_line { |line| break if line == "\r\n" }
            socket.write("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n8\r\n1234")
          end
          url = "http://127.0.0.1:#{server.addr[1]}/sample.png"

          expect { TerminalImage.public_send(method, url) }.to raise_error(TerminalImage::ImageTooLarge, /byte limit/)
          peer.value
          expect(socket.wait_readable(1)).to be_truthy
          expect(socket.read(1)).to be_nil
        ensure
          peer&.kill&.join
          socket&.close
        end
      end
    end
  end

  {
    depth: [3, 'Unsupported bit depth: 3'],
    interlace: [2, 'Invalid PNG interlace method: 2']
  }.each do |field, (value, message)|
    it "rejects an invalid PNG #{field} in the ANSI fallback" do
      stream = ChunkyPNG::Image.new(1, 1).to_datastream(color_mode: ChunkyPNG::COLOR_TRUECOLOR_ALPHA)
      stream.header_chunk.public_send("#{field}=", value)

      expect { TerminalImage.encode(StringIO.new(stream.to_blob), sixel: false, size: [1, 1]) }
        .to raise_error(ChunkyPNG::NotSupported, message)
    end
  end

  it 'rejects an invalid PNG interlace method before writing a reduced ANSI preview' do
    stream = ChunkyPNG::Image.new(2, 2).to_datastream
    stream.header_chunk.interlace = 2
    input = StringIO.new(stream.to_blob)

    expect do
      expect { TerminalImage.show(input, sixel: false, size: [1, 1]) }
        .to raise_error(ChunkyPNG::NotSupported, 'Invalid PNG interlace method: 2')
    end.not_to output.to_stdout
  end

  context 'when the ANSI fallback receives an unsupported image' do
    let(:svg) { '<svg xmlns="http://www.w3.org/2000/svg" width="1" height="1"></svg>' }

    before do
      allow(ENV).to receive(:fetch).and_call_original
      allow(ENV).to receive(:fetch).with('TERM_PROGRAM', nil).and_return(nil)
      allow(TerminalImage::Renderer).to receive(:which).with('img2sixel').and_return(nil)
      expect(TerminalImage::PngConverter).not_to receive(:image_magick_command)
    end

    %i[show encode].each do |method|
      it "rejects a local SVG in #{method} before launching ImageMagick" do
        Tempfile.create(['image', '.jpg']) do |file|
          file.write(svg)
          file.rewind

          expect { TerminalImage.public_send(method, file) }.to raise_error(TerminalImage::UnsupportedFormat)
        end
      end
    end

    %i[show_url encode_url].each do |method|
      context "with #{method}" do
        include_context 'with an image URL'
        let(:image) { svg }

        it 'rejects a downloaded SVG before launching ImageMagick' do
          expect { TerminalImage.public_send(method, url) }.to raise_error(TerminalImage::UnsupportedFormat)
        end
      end
    end

    it 'rejects unrecognized bytes before launching ImageMagick' do
      expect { TerminalImage.encode(StringIO.new('not an image')) }.to raise_error(TerminalImage::UnsupportedFormat)
    end

    it 'rejects a GIF header without dimensions before launching ImageMagick' do
      expect { TerminalImage.encode(StringIO.new('GIF89a')) }
        .to raise_error(TerminalImage::UnsupportedFormat, 'Could not determine image dimensions')
    end
  end

  context 'with an oversized Adam7 preview' do
    include_context 'with an image URL'
    let(:image) do
      stream = ChunkyPNG::Image.new(1, 1).to_datastream(interlace: true)
      stream.header_chunk.width = 80
      stream.header_chunk.height = 625_000
      stream.to_blob
    end

    before do
      allow(TerminalImage::AnsiEncoder).to receive(:terminal_width).and_return(80)
      expect(Array).not_to receive(:new).with(50_000_000)
      expect(Zlib::Inflate).not_to receive(:new)
    end

    it 'rejects the local preview before allocating its pixels' do
      expect { TerminalImage.show(StringIO.new(image), sixel: false) }
        .to raise_error(TerminalImage::ImageTooLarge, /Adam7 preview/).and output('').to_stdout
    end

    it 'rejects the downloaded preview before allocating its pixels' do
      expect { TerminalImage.show_url(url, sixel: false) }
        .to raise_error(TerminalImage::ImageTooLarge, /Adam7 preview/).and output('').to_stdout
    end
  end

  describe '#show_url' do
    include_context 'with an image URL'
    include_examples 'a bounded URL renderer', :show_url, :show

    context 'with ANSI fallback' do
      include_context 'with ANSI fallback'

      it 'prints the complete URL encoding with a final newline and returns nil' do
        encoding = File.open('spec/files/sample.png', 'rb') { |image| ansi_encoder.encode(image) }
        expect(TerminalImage.encode_url(url)).to eq(encoding)
        expect { expect(TerminalImage.show_url(url)).to be_nil }.to output("#{encoding}\n").to_stdout
      end
    end

    context 'with Kitty' do
      include_context 'with direct Kitty'
      it { expect { TerminalImage.show_url(url) }.to output("#{kitty_encoding}\n").to_stdout }
    end

    context 'with iTerm2' do
      let(:expected) { "\e]1337;#{File.read('spec/files/sample_encoded_iterm')}\a\n" }
      before { allow(ENV).to receive(:fetch) { 'iTerm.app' } }
      it { expect { TerminalImage.show_url(url) }.to output(expected).to_stdout }
    end

    context 'with sixel' do
      before { allow(ENV).to receive(:fetch) { 'Not a iTerm' } }
      [nil, true].each do |sixel|
        it "matches the local encoding printed with puts when sixel is #{sixel.inspect}" do
          encoding = File.open('spec/files/sample.png', 'rb') { |file| TerminalImage.encode(file, sixel: true) }
          expect(encoding).to start_with("\eP")
          expected = StringIO.new.tap { |stream| stream.puts(encoding) }.string
          expect { TerminalImage.show_url(url, sixel: sixel) }.to output(expected).to_stdout
        end
      end
    end

    context 'with ANSI selected' do
      include_context 'with ANSI selected and a sixel converter available'
      it { expect { TerminalImage.show_url(url, sixel: false) }.to output("#{ansi_output}\n").to_stdout }
    end
  end

  describe '#show' do
    let(:file) { File.open('spec/files/sample.png') }

    context 'with ANSI fallback' do
      include_context 'with ANSI fallback'

      it 'writes each row before encoding the next row and returns nil' do
        image = ChunkyPNG::Image.new(1, 3, ChunkyPNG::Color::TRANSPARENT)
        row = "\e[49m \e[0m"
        encoding = TerminalImage.encode(StringIO.new(image.to_blob))
        expect(encoding).to eq("#{row}\n#{row}")

        rows_encoded = 0
        allow(ansi_encoder).to receive(:encode_line).and_wrap_original do |encode_line, *pixels|
          expect($stdout.string).to eq("#{row}\n" * rows_encoded)
          rows_encoded += 1
          encode_line.call(*pixels)
        end

        expect do
          expect(TerminalImage.show(StringIO.new(image.to_blob))).to be_nil
        end.to output("#{encoding}\n").to_stdout
      end

      it 'streams rows larger than the retained output limit' do
        stub_const('TerminalImage::RetainedOutput::MAX_BYTES', 1)
        image = ChunkyPNG::Image.new(2, 3, ChunkyPNG::Color::TRANSPARENT)

        expect { TerminalImage.show(StringIO.new(image.to_blob)) }.to output("\e[49m  \e[0m\n" * 2).to_stdout
      end

      it 'prints one newline when no rows are yielded' do
        allow(ansi_encoder).to receive(:each_row)

        expect { expect(TerminalImage.show(file)).to be_nil }.to output("\n").to_stdout
      end

      it 'streams a tall non-interlaced PNG without building a raster' do
        width = 80
        height = 4097
        stream = ChunkyPNG::Image.new(1, 1).to_datastream(color_mode: ChunkyPNG::COLOR_TRUECOLOR_ALPHA)
        stream.header_chunk.width = width
        stream.header_chunk.height = height
        stream.data_chunks = ChunkyPNG::Chunk::ImageData.split_in_chunks("\0".b * ((1 + (width * 4)) * height))
        allow(ansi_encoder).to receive(:terminal_width).and_return(width)
        expect(ChunkyPNG::Canvas).not_to receive(:new)

        row = "\e[49m#{' ' * width}\e[0m\n"
        expect { TerminalImage.show(StringIO.new(stream.to_blob), sixel: false) }
          .to output(row * ((height + 1) / 2)).to_stdout
      end

      it 'rejects excess PNG scanlines before writing any output' do
        image = ChunkyPNG::Image.new(1, 1, ChunkyPNG::Color::BLACK)
        stream = image.to_datastream(color_mode: ChunkyPNG::COLOR_TRUECOLOR)
        stream.data_chunks = ChunkyPNG::Chunk::ImageData.split_in_chunks("\0".b * 5)

        expect do
          expect { TerminalImage.show(StringIO.new(stream.to_blob)) }
            .to raise_error(TerminalImage::ImageTooLarge, /PNG scanlines exceed/)
        end.not_to output.to_stdout
      end
    end

    context 'with Kitty' do
      include_context 'with direct Kitty'
      it { expect { TerminalImage.show(file) }.to output("#{kitty_encoding}\n").to_stdout }

      it 'reuses the JPEG type and preserves the input position when showing with Sixel' do
        allow(TerminalImage::Renderer).to receive(:which).with('img2sixel').and_call_original
        File.open('spec/files/sample.jpg', 'rb') do |image|
          image.pos = 16
          expect(FastImage).to receive(:type).with(image).once.and_call_original
          expect { TerminalImage.show(image) }.to output(/\A\eP/).to_stdout
          expect(image.pos).to eq(16)
        end
      end

      it 'prints sixel for an explicit sixel destination' do
        allow(TerminalImage::Renderer).to receive(:which).with('img2sixel').and_call_original
        expect(FastImage).not_to receive(:type)
        expected = TerminalImage.encode(file, sixel: true)
        expect(expected).to start_with("\eP")
        expect { TerminalImage.show(file, sixel: true) }.to output("#{expected}\n").to_stdout
      end

      [6144, 6145].each do |size|
        it "streams #{size} bytes with the same output as encode when both terminal markers are set" do
          allow(ENV).to receive(:fetch).with('TERM_PROGRAM', nil).and_return('iTerm.app')
          png = File.binread(png_path).ljust(size, "\xFF".b)
          image = StringIO.new(png)
          encoded = TerminalImage.encode(StringIO.new(png))
          first_frame = encoded[/\A.*?\e\\/]
          allow(image).to receive(:read).and_wrap_original do |read, length|
            expect(length).to be_between(1, 3072)
            expect($stdout.string).to eq(first_frame) if image.pos == 3072
            read.call(length)
          end

          expect { TerminalImage.show(image) }.to output("#{encoded}\n").to_stdout
        end
      end
    end

    context 'with iTerm2' do
      let(:expected) { "\e]1337;#{File.read('spec/files/sample_encoded_iterm')}\a\n" }
      before { allow(ENV).to receive(:fetch) { 'iTerm.app' } }
      it { expect { TerminalImage.show(file) }.to output(expected).to_stdout }

      %w[TMUX STY].each do |key|
        it "streams iTerm2 output when #{key} identifies a multiplexer in Kitty" do
          allow(ENV).to receive(:[]).with('TERM').and_return('xterm-kitty')
          allow(ENV).to receive(:[]).with(key).and_return('session')
          expect { TerminalImage.show(file) }.to output(expected).to_stdout
        end
      end

      { true => 'sixel', false => 'ANSI' }.each do |sixel, backend|
        it "prints #{backend} output when sixel is explicitly #{sixel}" do
          encoded = File.open(file.path, 'rb') { |image| TerminalImage.encode(image, sixel: sixel) }
          expect { TerminalImage.show(file, sixel: sixel) }.to output("#{encoded}\n").to_stdout
        end
      end

      it 'preserves the original image bytes and file encodings when transcoding is enabled' do
        path = 'spec/files/sample.png'
        encodings = [Encoding::ISO_8859_1, Encoding::UTF_8]
        File.open(path, 'r:ISO-8859-1:UTF-8') do |image|
          encoded = TerminalImage.encode(image)
          payload = encoded[/\A\e\]1337;[^:]+:([^\a]*)\a\z/, 1]
          expect(Base64.strict_decode64(payload)).to eq(File.binread(path))
          expect([image.external_encoding, image.internal_encoding]).to eq(encodings)

          image.rewind
          expect { TerminalImage.show(image) }.to output("#{encoded}\n").to_stdout
          expect([image.external_encoding, image.internal_encoding]).to eq(encodings)
        end
      end

      it 'raises without writing a frame when the image dimensions cannot be determined' do
        expect do
          expect { TerminalImage.show(StringIO.new('invalid image')) }
            .to raise_error(TerminalImage::InvalidImage, 'Could not determine image dimensions')
        end.to output('').to_stdout
      end

      it 'terminates a partial frame and propagates the image read error' do
        input = StringIO.new('abc')
        error = IOError.new('image read failed')
        allow(FastImage).to receive(:size).with(input).and_return([1, 1])
        allow(input).to receive(:read).and_wrap_original do |read, length|
          raise error if input.eof?

          read.call(length)
        end

        expect do
          expect { TerminalImage.show(input) }.to raise_error(IOError) { |raised| expect(raised).to equal(error) }
        end.to output("\e]1337;File=inline=1;width=1px;height=1px:YWJj\a\n").to_stdout
      end

      [0, 1, 2].each do |remainder|
        it "streams a multi-chunk image with #{remainder} trailing Base64 input bytes" do
          image = File.binread('spec/files/sample.png').ljust(150_000 + remainder, "\xff".b)
          encoded = TerminalImage.encode(StringIO.new(image))
          input = StringIO.new(image)
          allow(input).to receive(:read).and_wrap_original do |read, length|
            expect(length).to be_between(1, 64 * 1024)
            if input.pos >= 64 * 1024 && !input.eof?
              expect($stdout.string).to start_with("\e]1337;File=inline=1;")
              expect($stdout.string.split(':', 2).last).not_to be_empty
            end
            read.call(length)
          end

          expect { TerminalImage.show(input) }.to output("#{encoded}\n").to_stdout
        end
      end
    end

    context 'with sixel' do
      include_context 'with an img2sixel reference'

      before { allow(ENV).to receive(:fetch) { 'Not a iTerm' } }
      it { expect { TerminalImage.show(file) }.to output("#{sixel_output}\n").to_stdout }

      it 'streams explicitly selected sized sixel before the converter exits and bounds each write' do
        allow(ENV).to receive(:fetch) { 'iTerm.app' }
        allow(TerminalImage::PreviewSize).to receive(:window_size).and_return([24, 80, 640, 384])
        Dir.mktmpdir do |directory|
          signal = File.join(directory, 'continue')
          converter = File.join(directory, 'test converter')
          File.write(converter, <<~RUBY)
            #!#{RbConfig.ruby}
            require 'timeout'
            abort 'Unexpected size arguments' unless ARGV == %w[-S -w 80 -h 80]
            STDOUT.sync = true
            STDOUT.write('first')
            Timeout.timeout(5) { sleep(0.01) until File.exist?(#{signal.inspect}) }
            STDOUT.write('x' * 100_000)
          RUBY
          File.chmod(0o755, converter)
          allow(TerminalImage::Renderer).to receive(:which).with('img2sixel').and_return(converter)

          expect do
            allow($stdout).to receive(:write).and_wrap_original do |write, chunk|
              expect(chunk.bytesize).to be <= 16 * 1024
              result = write.call(chunk)
              File.write(signal, '') if chunk == 'first'
              result
            end
            TerminalImage.show(file, sixel: true, size: [10, 5])
          end.to output("first#{'x' * 100_000}\n").to_stdout
        end
      end

      ["already terminated\n", "binary \xFF".b].each do |encoded|
        it "matches puts for converter output #{encoded.inspect}" do
          with_converter_output(encoded) do
            encoding = TerminalImage.encode(file)
            expect(encoding.b).to eq(encoded.b)
            expected = StringIO.new.tap { |stream| stream.puts(encoding) }.string
            expect { TerminalImage.show(file) }.to output(expected).to_stdout
          end
        end
      end

      def with_converter_output(encoded)
        Dir.mktmpdir do |directory|
          converter = File.join(directory, 'test converter')
          File.write(converter, "#!#{RbConfig.ruby}\nSTDOUT.write(#{encoded.dump})\n")
          File.chmod(0o755, converter)
          allow(TerminalImage::Renderer).to receive(:which).with('img2sixel').and_return(converter)
          yield
        end
      end
    end

    context 'with ANSI selected' do
      include_context 'with ANSI selected and a sixel converter available'
      it { expect { TerminalImage.show(file, sixel: false) }.to output("#{ansi_output}\n").to_stdout }
    end
  end

  describe '#encode_url' do
    include_context 'with an image URL'
    include_examples 'a bounded URL renderer', :encode_url, :encode

    it 'rejects URL userinfo before connecting' do
      expect(download_http).not_to receive(:start)

      expect { TerminalImage.encode_url('http://user@example.com/sample.png') }
        .to raise_error(ArgumentError, /without userinfo/)
    end

    it 'rejects a redirect from HTTPS to HTTP before connecting to the target' do
      redirect = Net::HTTPFound.new('1.1', '302', 'Found')
      redirect['Location'] = url
      allow(redirect).to receive(:read_body)
      expect(download_http).to receive(:start)
        .with('example.com', 443, nil, use_ssl: true, max_retries: 0, download_deadline: a_kind_of(Numeric))
        .and_yield(http)
      expect(http).to receive(:request).once.and_yield(redirect).and_return(redirect)

      expect { TerminalImage.encode_url('https://example.com/sample.png') }
        .to raise_error(ArgumentError, 'HTTPS to HTTP redirect is forbidden')
    end

    context 'when a redirect reuses the HTTP connection' do
      let(:target) { have_attributes(path: '/redirected.png') }

      before do
        redirect = Net::HTTPFound.new('1.1', '302', 'Found')
        redirect['Location'] = '/redirected.png'
        allow(redirect).to receive(:read_body)
        expect(http).to receive(:request).with(have_attributes(path: '/sample.png'))
                                         .ordered.and_yield(redirect).and_return(redirect)
      end

      it 'retries once when the socket closes before the response arrives' do
        expect(http).to receive(:request).with(target).ordered.and_raise(EOFError)
        expect(http).to receive(:request).with(target).ordered.and_yield(response).and_return(response)
        expect(TerminalImage).to receive(:encode).with(an_instance_of(File), sixel: nil, size: nil) do |file|
          expect(file.read).to eq(image)
        end

        TerminalImage.encode_url(url)
      end

      it 'propagates the second connection failure without retrying again' do
        expect(http).to receive(:request).with(target).ordered.and_raise(Errno::EPIPE)
        expect(http).to receive(:request).with(target).ordered.and_raise(Errno::ECONNRESET)
        expect(TerminalImage).not_to receive(:encode)

        expect { TerminalImage.encode_url(url) }.to raise_error(Errno::ECONNRESET)
      end

      it 'does not retry or render a truncated response after receiving image bytes' do
        response['Content-Length'] = image.bytesize.to_s
        allow(response).to receive(:read_body).and_yield(image.byteslice(0, 16))
        expect(http).to receive(:request).with(target).once.ordered.and_yield(response)
        expect(TerminalImage).not_to receive(:encode)

        expect { TerminalImage.encode_url(url) }
          .to raise_error(EOFError, "Incomplete image download: received 16 of #{image.bytesize} bytes")
      end
    end

    it 'follows a signed relative redirect from a signed URL and writes only the final response' do
      redirect_body = 'Redirect body'
      stub_const('TerminalImage::URLDownload::MAX_BYTES', image.bytesize + redirect_body.bytesize)
      redirect = Net::HTTPFound.new('1.1', '302', 'Found')
      redirect['Location'] = '/redirected.png?signature=redirect%2Fsignature'
      allow(redirect).to receive(:read_body).and_yield(redirect_body)
      expect(http).to receive(:request).with(have_attributes(path: '/sample.png?token=image%2Ftoken'))
                                       .ordered.and_yield(redirect).and_return(redirect)
      expect(http).to receive(:request).with(have_attributes(path: redirect['Location']))
                                       .ordered.and_yield(response).and_return(response)
      allow(response).to receive(:read_body).and_yield(image)
      allow(TerminalImage::URLDownload).to receive(:write).and_wrap_original do |write, url, file, timeout:|
        expect(timeout).to eq(30)
        expect(file).to receive(:write).with(image).once.and_call_original
        write.call(url, file, timeout: timeout)
      end
      expect(TerminalImage).to receive(:encode) { |file| expect(file.read).to eq(image) }

      TerminalImage.encode_url("#{url}?token=image%2Ftoken")
    end

    context 'with an invalid redirect response' do
      let(:response) { Net::HTTPFound.new('1.1', '302', 'Found') }

      before do
        expect(download_http).to receive(:start).once.and_yield(http)
        expect(TerminalImage).not_to receive(:encode)
      end

      it 'propagates the HTTP error when the Location header is missing' do
        expect { TerminalImage.encode_url(url) }.to raise_error(Net::HTTPRetriableError) { |error|
          expect(error.response).to equal(response)
        }
      end

      it 'rejects a target with an unsupported URL scheme' do
        response['Location'] = 'ftp://example.com/sample.png'

        expect { TerminalImage.encode_url(url) }
          .to raise_error(ArgumentError, 'Expected an HTTP or HTTPS URL without userinfo')
      end
    end

    it 'rejects an oversized redirect body before following the redirect' do
      redirect = Net::HTTPFound.new('1.1', '302', 'Found')
      redirect['Location'] = '/redirected.png'
      allow(redirect).to receive(:read_body).and_yield(image + 'a')
      expect(http).to receive(:request).once.and_yield(redirect)
      expect(TerminalImage).not_to receive(:encode)

      expect { TerminalImage.encode_url(url) }.to raise_error(TerminalImage::ImageTooLarge, /byte limit/)
    end

    context 'with an HTTP error response' do
      let(:response) { Net::HTTPNotFound.new('1.1', '404', 'Not Found') }

      it 'checks the declared body size before raising the HTTP error' do
        response['Content-Length'] = (image.bytesize + 1).to_s
        expect(response).not_to receive(:read_body)

        expect { TerminalImage.encode_url(url) }.to raise_error(TerminalImage::ImageTooLarge, /byte limit/)
      end

      it 'propagates the HTTP error before reading the body' do
        expect(response).not_to receive(:read_body)
        expect(TerminalImage).not_to receive(:encode)

        expect { TerminalImage.encode_url(url) }.to raise_error(Net::HTTPClientException) { |error|
          expect(error.response).to equal(response)
        }
      end
    end

    context 'with a chain of distinct redirect targets' do
      let(:url) { 'http://example.com/image-0.png' }

      before do
        redirect_count.times do |index|
          redirect = Net::HTTPFound.new('1.1', '302', 'Found')
          redirect['Location'] = "/image-#{index + 1}.png"
          allow(redirect).to receive(:read_body)
          expect(http).to receive(:request).with(have_attributes(path: "/image-#{index}.png")).ordered
                                           .and_yield(redirect).and_return(redirect)
        end
      end

      context 'at the redirect limit' do
        let(:redirect_count) { 64 }

        it 'fetches and renders the final image' do
          expect(http).to receive(:request).with(have_attributes(path: '/image-64.png')).ordered
                                           .and_yield(response).and_return(response)
          expect(TerminalImage).to receive(:encode) { |file| expect(file.read).to eq(image) }

          TerminalImage.encode_url(url)
        end
      end

      context 'beyond the redirect limit' do
        let(:redirect_count) { 65 }

        it 'stops before fetching the next target or rendering' do
          expect(http).not_to receive(:request).with(have_attributes(path: '/image-65.png'))
          expect(TerminalImage).not_to receive(:encode)

          expect { TerminalImage.encode_url(url) }.to raise_error(ArgumentError, 'Too many HTTP redirects')
        end
      end
    end

    context 'with Kitty' do
      include_context 'with direct Kitty'
      it { expect(TerminalImage.encode_url(url)).to eq(kitty_encoding) }
    end

    context 'with iTerm2' do
      let(:expected) { "\e]1337;#{File.read('spec/files/sample_encoded_iterm')}\a" }
      before { allow(ENV).to receive(:fetch) { 'iTerm.app' } }
      it { expect(TerminalImage.encode_url(url)).to eq(expected) }
    end

    context 'with sixel' do
      before { allow(ENV).to receive(:fetch) { 'Not a iTerm' } }
      it 'matches sixel output from the local image' do
        local_encoding = File.open('spec/files/sample.png', 'rb') { |file| TerminalImage.encode(file) }
        expect(local_encoding).not_to be_empty
        expect(TerminalImage.encode_url(url, sixel: true)).to eq(local_encoding)
      end
    end

    context 'with ANSI selected' do
      include_context 'with ANSI selected and a sixel converter available'
      it { expect(TerminalImage.encode_url(url, sixel: false)).to eq(ansi_output) }

      it 'rejects downloaded previews that exceed the ANSI output byte limit' do
        stub_const('TerminalImage::RetainedOutput::MAX_BYTES', 1)

        expect { TerminalImage.encode_url(url, sixel: false) }
          .to raise_error(TerminalImage::ImageTooLarge, 'ANSI output exceeds the 1 byte limit')
      end
    end
  end

  context 'when sixel conversion fails' do
    around do |example|
      Tempfile.create('invalid-image') do |file|
        file.write('not an image')
        file.flush
        @invalid_image = file
        example.run
      end
    end

    before do
      allow(ENV).to receive(:fetch) { 'Not a iTerm' }
    end

    it 'raises a conversion error from encode and restores the file position' do
      @invalid_image.pos = 4
      expect { TerminalImage.encode(@invalid_image, sixel: true) }
        .to raise_error(TerminalImage::ConversionError, /img2sixel could not convert the image.*exit \d+/)
      expect(@invalid_image.pos).to eq(4)
    end

    it 'raises a conversion error from show without printing' do
      expect do
        expect { TerminalImage.show(@invalid_image) }.to raise_error(TerminalImage::ConversionError)
      end.not_to output.to_stdout
    end

    %i[encode show].each do |method|
      it "raises from #{method} without printing when the converter succeeds with no output" do
        Dir.mktmpdir do |directory|
          converter = File.join(directory, 'test converter')
          File.write(converter, "#!#{RbConfig.ruby}\nwarn 'no Sixel data produced'\n")
          File.chmod(0o755, converter)
          allow(TerminalImage::Renderer).to receive(:which).with('img2sixel').and_return(converter)

          expect do
            expect { TerminalImage.public_send(method, @invalid_image) }.to raise_error(
              TerminalImage::ConversionError, /img2sixel could not convert the image.*exit 0.*: no Sixel data produced/
            )
          end.not_to output.to_stdout
        end
      end
    end

    it 'reports diagnostics and only prints partial output from show' do
      Dir.mktmpdir do |directory|
        converter = File.join(directory, 'test converter')
        File.write(converter, <<~RUBY)
          #!#{RbConfig.ruby}
          STDOUT.sync = true
          STDOUT.write('partial')
          STDERR.write('diagnostic ' * 20_000)
          exit 7
        RUBY
        File.chmod(0o755, converter)
        allow(TerminalImage::Renderer).to receive(:which).with('img2sixel').and_return(converter)

        expect do
          expect { TerminalImage.show(@invalid_image) }.to raise_error(
            TerminalImage::ConversionError, /img2sixel could not convert the image.*exit 7.*: diagnostic/
          )
        end.to output('partial').to_stdout

        expect do
          expect { TerminalImage.encode(@invalid_image) }.to raise_error(
            TerminalImage::ConversionError, /img2sixel could not convert the image.*exit 7.*: diagnostic/
          )
        end.not_to output.to_stdout
      end
    end
  end

  describe '#encode' do # rubocop:disable Metrics/BlockLength
    let(:file) { File.open('spec/files/sample.png') }

    context 'with Kitty' do
      include_context 'with direct Kitty'

      it 'selects Kitty for PNG before Sixel' do
        expect(TerminalImage::Renderer).not_to receive(:which)
        expect(TerminalImage.encode(file)).to eq(kitty_encoding)
      end

      it 'selects Kitty for PNG when the iTerm2 marker is also set' do
        allow(ENV).to receive(:fetch).with('TERM_PROGRAM', nil).and_return('iTerm.app')
        expect(TerminalImage.encode(file)).to eq(kitty_encoding)
      end

      it 'selects sixel for an explicit sixel destination' do
        expect(FastImage).not_to receive(:type)
        expect(TerminalImage::SixelEncoder).to receive(:render)
          .with(file, sixel_converter, nil, preview: anything).and_return('sixel output')
        expect(TerminalImage.encode(file, sixel: true)).to eq('sixel output')
      end

      it 'selects ANSI for an explicit ANSI destination' do
        expect(TerminalImage::Renderer).not_to receive(:which)
        expect(TerminalImage.encode(file, sixel: false)).to eq(TerminalImage::AnsiEncoder.encode(file))
      end

      context 'without img2sixel' do
        let(:sixel_converter) { nil }

        it 'reuses the JPEG type for ANSI conversion' do
          image = StringIO.new(File.binread('spec/files/sample.jpg'))
          expect(FastImage).to receive(:type).with(image).once.and_call_original
          expect(TerminalImage::PngConverter).to receive(:prepare)
            .with(image, type: :jpeg, bounds: anything, check_target: anything).and_yield(file)

          expect(TerminalImage.encode(image)).to eq(TerminalImage::AnsiEncoder.encode(file))
        end

        it 'reuses the PNG type when Kitty cannot determine pixel bounds' do
          allow(TerminalImage::PreviewSize).to receive(:pixel_bounds).and_return(nil)
          expect(FastImage).to receive(:type).with(file).once.and_call_original

          expect(TerminalImage.encode(file, size: [1, 1]))
            .to eq(TerminalImage::AnsiEncoder.encode(file, width: 1, height: 2))
        end

        it 'detects the type again when the same input changes between previews' do
          image = StringIO.new(File.binread(png_path))
          expect(TerminalImage.encode(image)).to eq(kitty_encoding)

          image.string = 'unknown format'
          expect { TerminalImage.encode(image) }.to raise_error(TerminalImage::UnsupportedFormat)
        end

        it 'reuses an unknown type when ANSI rejects the input' do
          image = StringIO.new('unknown format')
          expect(FastImage).to receive(:type).with(image).once.and_call_original

          expect { TerminalImage.encode(image) }.to raise_error(TerminalImage::UnsupportedFormat)
        end
      end

      it 'restores the input position when the Kitty probe raises' do
        file.pos = 16
        allow(FastImage).to receive(:type).with(file).and_raise(IOError)

        expect { TerminalImage.encode(file) }.to raise_error(IOError)
        expect(file.pos).to eq(16)
      end

      it 'reuses the JPEG type and preserves the input position when encoding with Sixel' do
        allow(TerminalImage::Renderer).to receive(:which).with('img2sixel').and_call_original
        File.open('spec/files/sample.jpg', 'rb') do |image|
          image.pos = 16
          expect(FastImage).to receive(:type).with(image).once.and_call_original
          expect(TerminalImage.encode(image)).to start_with("\eP")
          expect(image.pos).to eq(16)
        end
      end

      it 'reuses an unknown type when encoding Sixel input' do
        allow(TerminalImage::Renderer).to receive(:which).with('img2sixel').and_call_original
        image = StringIO.new("\ePq~\e\\")
        expect(FastImage).to receive(:type).with(image).once.and_call_original

        expect(TerminalImage.encode(image)).to start_with("\eP")
      end

      %w[TMUX STY].each do |key|
        it "keeps Sixel available when #{key} identifies a multiplexer" do
          allow(ENV).to receive(:[]).with(key).and_return('session')
          expect(TerminalImage::SixelEncoder).to receive(:render)
            .with(file, sixel_converter, nil, preview: anything).and_return('sixel output')
          expect(TerminalImage.encode(file)).to eq('sixel output')
        end
      end

      it 'falls back to ANSI for ambiguous terminals without Sixel' do
        allow(ENV).to receive(:[]).with('TERM').and_return('screen-256color')
        allow(TerminalImage::Renderer).to receive(:which).with('img2sixel').and_return(nil)
        expect(TerminalImage.encode(file)).to eq(TerminalImage::AnsiEncoder.encode(file))
      end
    end

    context 'with iTerm2' do
      let(:expected) { "\e]1337;#{File.read('spec/files/sample_encoded_iterm')}\a" }
      before { allow(ENV).to receive(:fetch) { 'iTerm.app' } }
      it { expect(TerminalImage.encode(file)).to eq(expected) }

      [0, 1, 2].each do |remainder|
        it "encodes with bounded reads and #{remainder} trailing Base64 input bytes" do
          image = File.binread('spec/files/sample.png').ljust(150_000 + remainder, "\xff".b)
          input = StringIO.new(image)
          header = expected.split(':', 2).first
          frame = "#{header}:#{Base64.strict_encode64(image)}\a"
          payload_reads = 0
          allow(input).to receive(:read).and_wrap_original do |read, length|
            expect(length).to be_between(1, 64 * 1024)
            payload_reads += 1 if length > 1024 && !input.eof?
            read.call(length)
          end

          expect(TerminalImage.encode(input)).to eq(frame)
          expect(payload_reads).to be >= 3
        end
      end

      it 'preserves image bytes and IO encoding when transcoding is enabled' do
        path = 'spec/files/sample.png'
        File.open(path, 'rb') { |image| expect(TerminalImage.encode(image)).to eq(expected) }

        File.open(path, 'r:ISO-8859-1:UTF-8') do |image|
          output = TerminalImage.encode(image)
          payload = output[/\A\e\]1337;[^:]+:([^\a]*)\a\z/, 1]

          expect(Base64.strict_decode64(payload)).to eq(File.binread(path))
          expect(output).to eq(expected)
          expect([image.external_encoding, image.internal_encoding]).to eq([Encoding::ISO_8859_1, Encoding::UTF_8])
        end
      end

      it 'uses sixel for an explicitly selected destination' do
        expect(TerminalImage.encode(file, sixel: true)).to start_with("\eP")
      end

      it 'raises when the image dimensions cannot be determined' do
        File.open(__FILE__, 'rb') do |invalid_image|
          expect { TerminalImage.encode(invalid_image) }
            .to raise_error(TerminalImage::InvalidImage, 'Could not determine image dimensions') do |error|
              expect(error).to be_a(TerminalImage::UnsupportedFormat)
            end
        end
      end
    end

    context 'with sixel' do
      include_context 'with an img2sixel reference'

      before { allow(ENV).to receive(:fetch) { 'Not a iTerm' } }
      it { expect(TerminalImage.encode(file)).to eq(sixel_output) }
      it { expect(TerminalImage.encode(file, sixel: true)).to eq(sixel_output) }

      it 'encodes and streams StringIO from the beginning while preserving its position' do
        image = StringIO.new(File.binread(file.path))
        image.pos = 16

        expect(TerminalImage.encode(image, sixel: true)).to eq(sixel_output)
        expect(image.pos).to eq(16)

        expect { TerminalImage.show(image, sixel: true) }.to output("#{sixel_output}\n").to_stdout
        expect(image.pos).to eq(16)
      end

      it 'encodes and streams an unlinked file from the beginning' do
        local_encoding = TerminalImage.encode(file)
        expect(local_encoding).not_to be_empty

        Tempfile.create('image') do |image|
          image.binmode
          image.write(File.binread(file.path))
          image.flush
          File.unlink(image.path)
          position = image.pos

          expect(TerminalImage.encode(image)).to eq(local_encoding)
          expect(image.pos).to eq(position)

          expected_output = StringIO.new
          expected_output.puts(local_encoding)
          expect { TerminalImage.show(image) }.to output(expected_output.string).to_stdout
          expect(image.pos).to eq(position)
        end
      end
    end

    context 'with ANSI selected' do
      include_context 'with ANSI selected and a sixel converter available'
      it { expect(TerminalImage.encode(file, sixel: false)).to eq(ansi_output) }
    end

    context 'without iTerm2 and with PATH unset' do
      before do
        allow(ENV).to receive(:fetch).with('TERM_PROGRAM', nil).and_return(nil)
        allow(ENV).to receive(:[]).with('PATH').and_return(nil)
      end
      before { allow(TerminalImage::AnsiEncoder).to receive(:terminal_width) { 30 } }

      it 'falls back to ANSI colors' do
        expect(TerminalImage.encode(file)).to eq(TerminalImage::AnsiEncoder.encode(File.open(file.path), width: 30))
      end

      it 'falls back to ANSI when the destination supports sixel but the converter is missing' do
        expect(TerminalImage.encode(file, sixel: true))
          .to eq(TerminalImage::AnsiEncoder.encode(File.open(file.path), width: 30))
      end

      it 'matches binary-mode ANSI output while preserving the input encodings' do
        path = 'spec/files/sample.png'
        expected = File.open(path, 'rb') { |input| TerminalImage.encode(input) }

        File.open(path, 'r:ISO-8859-1:UTF-8') do |input|
          expect(TerminalImage.encode(input)).to eq(expected)
          expect([input.external_encoding, input.internal_encoding]).to eq([Encoding::ISO_8859_1, Encoding::UTF_8])
        end
      end

      it 'reports an incomplete PNG chunk while preserving the input encodings' do
        png = ChunkyPNG::Image.new(1, 1).to_blob

        Tempfile.create do |truncated|
          truncated.binmode
          truncated.write(png.byteslice(0, png.bytesize - 1))
          truncated.flush

          File.open(truncated.path, 'r:ISO-8859-1:UTF-8') do |input|
            expect { TerminalImage.encode(input) }
              .to raise_error(ChunkyPNG::ExpectationFailed, "Couldn't read 4 bytes from PNG chunk IEND.")
            expect([input.external_encoding, input.internal_encoding]).to eq([Encoding::ISO_8859_1, Encoding::UTF_8])
          end
        end
      end

      it 'raises for GIF input when PATH is unset' do
        expect { TerminalImage.encode(File.open('spec/files/sample.gif')) }
          .to raise_error(TerminalImage::UnsupportedFormat, /Install ImageMagick to show gif images/)
      end

      it 'keeps UnsupportedFormat rescuable as UnsupportedTerminal' do
        expect(TerminalImage::UnsupportedFormat.ancestors).to include(TerminalImage::UnsupportedTerminal)
      end
    end

    context 'with animated GIFs in the ANSI fallback' do
      before do
        available = TerminalImage::PngConverter.send(:with_verified_converter) { true }
        skip 'ImageMagick is not installed' unless available

        allow(ENV).to receive(:fetch).with('TERM_PROGRAM', nil).and_return(nil)
        allow(TerminalImage::Renderer).to receive(:which).and_call_original
        allow(TerminalImage::Renderer).to receive(:which).with('img2sixel').and_return(nil)
        allow(TerminalImage::AnsiEncoder).to receive(:terminal_width).and_return(10)
      end

      it 'preserves the logical background and places the first frame at its offset' do
        green = "\e[38;2;0;255;0m\e[48;2;0;255;0m"
        red = "\e[38;2;255;0;0m\e[48;2;255;0;0m"
        expect_gif_canvas('offset-opaque.gif', green + ('▀' * 10), "#{green}▀▀▀▀#{red}▀▀#{green}▀▀▀▀")
      end

      it 'preserves transparency inside and outside the first frame' do
        default_background = "\e[49m"
        red = "\e[38;2;255;0;0m▀"
        expect_gif_canvas('offset-transparent.gif', default_background + (' ' * 10),
                          "#{default_background}    #{red}#{' ' * 5}")
      end

      def expect_gif_canvas(name, background_row, frame_row)
        rows = [background_row, background_row, frame_row, background_row, background_row]

        File.open("spec/files/#{name}", 'rb') do |gif|
          expect(TerminalImage.encode(gif)).to eq(rows.map { |row| "#{row}\e[0m" }.join("\n"))
        end
      end
    end

    context 'when the ANSI fallback cannot read the console size' do
      before do
        allow(ENV).to receive(:fetch).with('TERM_PROGRAM', nil).and_return(nil)
        allow(ENV).to receive(:fetch).with('COLUMNS', nil).and_return('1')
        allow(TerminalImage::Renderer).to receive(:which).with('img2sixel').and_return(nil)
        console = instance_double(IO)
        allow(IO).to receive(:console).and_return(console)
        allow(console).to receive(:winsize).and_raise(Errno::ENOTTY)
      end

      it 'renders the image at the width from COLUMNS' do
        red = ChunkyPNG::Color.rgb(255, 0, 0)
        image = StringIO.new(ChunkyPNG::Image.new(2, 1, red).to_blob)

        expect(TerminalImage.encode(image)).to eq("\e[38;2;255;0;0m\e[49m▀\e[0m")
      end
    end

    context 'without iTerm2 and libsixel but with ImageMagick' do # rubocop:disable Metrics/BlockLength
      let(:gif) { File.open('spec/files/sample.gif') }
      let(:status) { instance_double(Process::Status, success?: true) }
      let(:png) { File.binread('spec/files/sample.png') }
      let(:gif_options) { %w[gif:-[0] -background #ffffff -coalesce -auto-orient -sample 30x30!> png:-] }
      let(:probe_timeout) { TerminalImage::PngConverter::PROBE_TIMEOUT }
      let(:conversion_timeout) { TerminalImage::PngConverter::CONVERSION_TIMEOUT }
      let(:policy_env) { hash_including('HOME' => nil, 'XDG_CONFIG_HOME' => kind_of(String)) }
      let(:magick) { File.join(@command_directory, 'magick') }
      let(:convert) { File.join(@command_directory, 'convert') }

      around do |example|
        Dir.mktmpdir do |directory|
          @command_directory = directory
          example.run
        end
      end

      before { allow(ENV).to receive(:fetch) { 'Not a iTerm' } }
      before { allow(ENV).to receive(:[]).and_call_original }
      before { allow(ENV).to receive(:[]).with('PATH').and_return(@command_directory) }
      before { allow(ENV).to receive(:[]).with('PATHEXT').and_return(nil) }
      before { allow(TerminalImage::AnsiEncoder).to receive(:terminal_width) { 30 } }
      before do
        allow(TerminalImage::PngConverter).to receive(:pipe) do |*_args, &collect|
          [collect.call(StringIO.new(png)), status]
        end
      end
      before { allow(TerminalImage::ImageMagickPolicy).to receive(:policy_verified?).and_return(true) }

      def stub_command(path, version: 'Version: ImageMagick')
        File.write(path, version)
        File.chmod(0o755, path)
        probe_status = instance_double(Process::Status, success?: true)
        allow(TerminalImage::PngConverter).to receive(:pipe)
          .with([path, '-version'], probe_timeout, err: %i[child out])
          .and_return([version, probe_status])
      end

      it 'encodes PNG as ANSI without probing or invoking ImageMagick' do
        stub_command(magick)
        allow(TerminalImage::PngConverter).to receive(:prepare).and_call_original

        expect(TerminalImage.encode(file)).to eq(TerminalImage::AnsiEncoder.encode(File.open(file.path), width: 30))
        expect(TerminalImage::PngConverter).not_to have_received(:pipe)
        expect(TerminalImage::PngConverter).not_to have_received(:prepare)
      end

      it 'probes magick once and converts the first frame on every render' do
        stub_command(magick)
        stub_command(convert)
        expected = TerminalImage::AnsiEncoder.encode(File.open(file.path), width: 30)
        2.times { expect(TerminalImage.encode(gif)).to eq(expected) }

        expect(TerminalImage::PngConverter).to have_received(:pipe)
          .with([magick, '-version'], probe_timeout, err: %i[child out]).once
        expect(TerminalImage::PngConverter).not_to have_received(:pipe)
          .with([convert, '-version'], probe_timeout, err: %i[child out])
        expect(TerminalImage::PngConverter).to have_received(:pipe)
          .with([magick, *TerminalImage::PngConverter::RESOURCE_LIMITS,
                 *gif_options], conversion_timeout, input: gif, env: policy_env).twice
      end

      it 'checks the fitted GIF preview against the output limit using one dimension probe' do
        stub_command(magick)
        expected = TerminalImage::AnsiEncoder.encode(StringIO.new(png), width: 2, height: 2)
        stub_const('TerminalImage::RetainedOutput::MAX_BYTES', expected.bytesize)
        expect(FastImage).to receive(:size).with(gif).once.and_call_original

        expect(TerminalImage.encode(gif, sixel: false, size: [2, 1])).to eq(expected)
      end

      it 'streams local and downloaded GIFs regardless of the retained output limit' do
        stub_command(magick)
        url = 'https://example.com/sample.gif'
        allow(TerminalImage::URLDownload).to receive(:write) { |_, file| file.write(File.binread(gif.path)) }
        expected = TerminalImage::AnsiEncoder.encode(StringIO.new(png), width: 30)
        stub_const('TerminalImage::RetainedOutput::MAX_BYTES', 1)

        expect { TerminalImage.show(gif, sixel: false) }.to output("#{expected}\n").to_stdout
        expect { TerminalImage.show_url(url, sixel: false) }.to output("#{expected}\n").to_stdout
      end

      it 'uses the same terminal width for GIF conversion and ANSI row output' do
        stub_command(magick)
        expect(TerminalImage::AnsiEncoder).to receive(:terminal_width).once.and_return(30)
        expected = TerminalImage::AnsiEncoder.encode(StringIO.new(png), width: 30)

        expect { TerminalImage.show(gif) }.to output("#{expected}\n").to_stdout
        expect(TerminalImage::PngConverter).to have_received(:pipe)
          .with([magick, *TerminalImage::PngConverter::RESOURCE_LIMITS,
                 *gif_options], conversion_timeout, input: gif, env: policy_env).once
      end

      it 'retries a failed magick probe and caches the successful retry' do
        stub_command(magick)
        failed_status = instance_double(Process::Status, success?: false)
        allow(TerminalImage::PngConverter).to receive(:pipe)
          .with([magick, '-version'], probe_timeout, err: %i[child out])
          .and_return(['Temporary failure', failed_status], ['Version: ImageMagick', status])

        expect { TerminalImage.encode(gif) }
          .to raise_error(TerminalImage::UnsupportedFormat, /Install ImageMagick/)
        expected = TerminalImage::AnsiEncoder.encode(File.open(file.path), width: 30)
        2.times { expect(TerminalImage.encode(gif)).to eq(expected) }

        expect(TerminalImage::PngConverter).to have_received(:pipe)
          .with([magick, '-version'], probe_timeout, err: %i[child out]).twice
        expect(TerminalImage::PngConverter).to have_received(:pipe)
          .with(anything, conversion_timeout, input: gif, env: policy_env).twice
      end

      it 'validates the executable discovered after PATH changes' do
        stub_command(magick)
        TerminalImage.encode(gif)

        Dir.mktmpdir do |directory|
          new_magick = File.join(directory, 'magick')
          stub_command(new_magick)
          allow(ENV).to receive(:[]).with('PATH').and_return(directory)
          TerminalImage.encode(gif)

          expect(TerminalImage::PngConverter).to have_received(:pipe)
            .with([new_magick, '-version'], probe_timeout, err: %i[child out]).once
          expect(TerminalImage::PngConverter).to have_received(:pipe)
            .with([new_magick, *TerminalImage::PngConverter::RESOURCE_LIMITS,
                   *gif_options], conversion_timeout, input: gif, env: policy_env)
        end
      end

      it 'validates and invokes the executable found through a symlink followed by dot-dot' do
        target = File.join(@command_directory, 'target')
        Dir.mkdir(target)
        Dir.mkdir(File.join(target, 'bin'))
        link = File.join(@command_directory, 'link')
        File.symlink(File.join(target, 'bin'), link)
        path = File.join(link, '..')
        executable = File.join(path, 'magick')
        stub_command(executable)
        stub_command(magick, version: 'Another conversion tool')
        allow(ENV).to receive(:[]).with('PATH').and_return(path)

        TerminalImage.encode(gif)

        expect(TerminalImage::PngConverter).to have_received(:pipe)
          .with([executable, '-version'], probe_timeout, err: %i[child out]).once
        expect(TerminalImage::PngConverter).to have_received(:pipe)
          .with([executable, *TerminalImage::PngConverter::RESOURCE_LIMITS,
                 *gif_options], conversion_timeout, input: gif, env: policy_env)
      end

      it 'revalidates convert when its contents change at the same path' do
        stub_command(convert)
        TerminalImage.encode(gif)

        stub_command(convert, version: 'Another conversion tool')
        2.times do
          expect { TerminalImage.encode(gif) }
            .to raise_error(TerminalImage::UnsupportedFormat, /Install ImageMagick/)
        end
        expect(TerminalImage::PngConverter).to have_received(:pipe)
          .with([convert, '-version'], probe_timeout, err: %i[child out]).twice
        expect(TerminalImage::PngConverter).to have_received(:pipe)
          .with(anything, conversion_timeout, input: gif, env: policy_env).once
      end

      it 'falls back to convert without magick' do
        stub_command(convert)
        TerminalImage.encode(gif)
        expect(TerminalImage::PngConverter).to have_received(:pipe)
          .with([convert, *TerminalImage::PngConverter::RESOURCE_LIMITS,
                 *gif_options], conversion_timeout, input: gif, env: policy_env)
      end

      context 'with two convert executables on PATH' do
        let(:later_directory) { File.join(@command_directory, 'later') }
        let(:later_convert) { File.join(later_directory, 'convert') }

        before do
          Dir.mkdir(later_directory)
          allow(ENV).to receive(:[]).with('PATH').and_return(
            [@command_directory, later_directory].join(File::PATH_SEPARATOR)
          )
          stub_command(convert, version: 'Another conversion tool')
        end

        it 'renders the GIF using the later ImageMagick convert' do
          stub_command(later_convert)
          expected = TerminalImage::AnsiEncoder.encode(file, width: 30)

          2.times { expect(TerminalImage.encode(gif)).to eq(expected) }
          expect(TerminalImage::PngConverter).to have_received(:pipe)
            .with([convert, '-version'], probe_timeout, err: %i[child out]).once
          expect(TerminalImage::PngConverter).to have_received(:pipe)
            .with([later_convert, '-version'], probe_timeout, err: %i[child out]).once
          expect(TerminalImage::PngConverter).to have_received(:pipe)
            .with([later_convert, *TerminalImage::PngConverter::RESOURCE_LIMITS, *gif_options],
                  conversion_timeout, input: gif, env: policy_env).twice
        end

        it 'selects the earlier convert after it is replaced with ImageMagick' do
          stub_command(later_convert)
          TerminalImage.encode(gif)

          File.unlink(convert)
          stub_command(convert)
          TerminalImage.encode(gif)

          expect(TerminalImage::PngConverter).to have_received(:pipe)
            .with([later_convert, *TerminalImage::PngConverter::RESOURCE_LIMITS, *gif_options],
                  conversion_timeout, input: gif, env: policy_env).once.ordered
          expect(TerminalImage::PngConverter).to have_received(:pipe)
            .with([convert, *TerminalImage::PngConverter::RESOURCE_LIMITS, *gif_options],
                  conversion_timeout, input: gif, env: policy_env).once.ordered
        end

        it 'raises UnsupportedFormat when both candidates fail validation' do
          stub_command(later_convert, version: 'A different conversion tool')

          expect { TerminalImage.encode(gif) }
            .to raise_error(TerminalImage::UnsupportedFormat, /Install ImageMagick to show gif images/)
          expect(TerminalImage::PngConverter).to have_received(:pipe)
            .with([later_convert, '-version'], probe_timeout, err: %i[child out]).once
          expect(TerminalImage::PngConverter).not_to have_received(:pipe)
            .with(anything, conversion_timeout, input: gif, env: policy_env)
        end
      end

      it 'rejects oversized images before converting them' do
        stub_command(magick)
        allow(FastImage).to receive(:size) { [10_000, 10_000] }
        expect { TerminalImage.encode(gif) }.to raise_error(TerminalImage::ImageTooLarge)
        expect(TerminalImage::PngConverter).not_to have_received(:pipe)
          .with(anything, conversion_timeout, input: gif, env: policy_env)
      end

      %w[magick convert].each do |command|
        it "reports only the #{command} command name when conversion fails" do
          stub_command(File.join(@command_directory, command))
          allow(status).to receive(:success?) { false }
          expect { TerminalImage.encode(gif) }
            .to raise_error(TerminalImage::UnsupportedFormat, "#{command} could not convert the image to PNG")
        end
      end
    end
  end
end
