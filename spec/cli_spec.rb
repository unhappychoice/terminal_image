# frozen_string_literal: true

require 'open3'
require 'rbconfig'
require 'socket'
require 'tmpdir'

RSpec.describe 'terminal_image command' do
  let(:executable) { File.expand_path('../exe/terminal_image', __dir__) }
  let(:image) { File.expand_path('files/sample.png', __dir__) }

  def run_command(*args, chdir: '.', **env)
    terminal_env = { 'TERM_PROGRAM' => 'iTerm.app', 'TERM' => 'xterm', 'TMUX' => nil, 'STY' => nil }
    # A new session keeps IO.console from opening the parent terminal.
    Open3.capture3(terminal_env.merge(env), RbConfig.ruby, '-e', 'Process.setsid; exec(*ARGV)', '--',
                   RbConfig.ruby, executable, *args, chdir: chdir)
  end

  def run_ansi_command(*args, **env)
    Dir.mktmpdir do |directory|
      # Bundler needs Git to load the gemspec in the subprocess.
      File.symlink(Bundler.which('git'), File.join(directory, 'git'))
      run_command(*args, 'TERM_PROGRAM' => nil, 'PATH' => directory, 'COLUMNS' => '80', **env)
    end
  end

  it 'packages and registers the command as a gem executable' do
    gemspec = Gem::Specification.load(File.expand_path('../terminal_image.gemspec', __dir__))

    expect(gemspec.executables).to include('terminal_image')
    expect(gemspec.files).to include(File.join(gemspec.bindir, 'terminal_image'))
  end

  it 'prints help to stdout and exits successfully' do
    stdout, stderr, status = run_command('--help')

    expect(status).to be_success
    expect(stdout).to include('Usage: terminal_image [options] PATH_OR_URL [PATH_OR_URL ...]', '--size COLSxROWS')
    expect(stderr).to be_empty
    expect(File.executable?(executable)).to be(true)
  end

  it 'renders a local PNG to stdout through the ANSI fallback' do
    stdout, stderr, status = run_ansi_command(image, 'COLUMNS' => '12')

    expect(stderr).to be_empty
    expect(status).to be_success
    expect(stdout).to include("\e[38;2;", '▀')
  end

  it 'limits both axes when previewing a local PNG' do
    stdout, stderr, status = run_ansi_command('--size=40x3', image)

    expect(stderr).to be_empty
    expect(status).to be_success
    expect(stdout.gsub(/\e\[[0-9;]*m/, '').lines(chomp: true).map(&:length)).to eq([6, 6, 6])
  end

  it 'renders a symlink to a regular file' do
    Dir.mktmpdir do |directory|
      path = File.join(directory, 'linked.png')
      File.symlink(image, path)
      preview, = run_command(image)
      stdout, stderr, status = run_command(path)

      expect(status).to be_success
      expect(stderr).to be_empty
      expect(stdout).to eq(preview)
    end
  end

  it 'rejects a FIFO substituted at open time and continues the batch', if: File.respond_to?(:mkfifo) do
    Dir.mktmpdir do |directory|
      path = File.join(directory, 'changed.png')
      File.binwrite(path, File.binread(image))
      preload = File.join(directory, 'replace_input.rb')
      File.write(preload, <<~'RUBY')
        require 'timeout'

        File.singleton_class.prepend(Module.new do
          def open(path, ...)
            return super unless path == ENV['TERMINAL_IMAGE_TEST_INPUT']

            File.unlink(path)
            File.mkfifo(path)
            Timeout.timeout(2) { super }
          end
        end)
      RUBY
      preview, = run_command(image)
      rubyopt = [ENV['RUBYOPT'], "-r#{preload}"].compact.join(' ')
      stdout, stderr, status = run_command(path, image, 'RUBYOPT' => rubyopt, 'TERMINAL_IMAGE_TEST_INPUT' => path)

      expect(File.pipe?(path)).to be(true)
      expect(status.exitstatus).to eq(1)
      expect(stderr).to eq("terminal_image: [1] #{path}: Not a regular file: #{path.inspect}\n")
      expect(stdout).to eq("[1] #{path}\n\n[2] #{image}\n#{preview}")
    end
  end

  it 'labels local images in argument order and applies the size limit to each' do
    Dir.mktmpdir do |directory|
      small = File.join(directory, 'small.png')
      ChunkyPNG::Image.new(1, 1, ChunkyPNG::Color::WHITE).save(small)
      large_preview, = run_ansi_command('--size=40x3', image)
      small_preview, = run_ansi_command('--size=40x3', small)
      stdout, stderr, status = run_ansi_command('--size=40x3', image, small)

      expect(status).to be_success
      expect(stderr).to be_empty
      expect(stdout).to eq("[1] #{image}\n#{large_preview}\n[2] #{small}\n#{small_preview}")
      expect(large_preview.lines.count).to eq(3)
      expect(small_preview.gsub(/\e\[[0-9;]*m/, '')).to eq("▀\n")
    end
  end

  {
    'after the first path' => 1,
    'before the first path' => 0
  }.each do |position, separator_index|
    it "honors the option separator #{position} with POSIXLY_CORRECT set" do
      Dir.mktmpdir do |directory|
        second = '-second.png'
        second_path = File.join(directory, second)
        ChunkyPNG::Image.new(1, 1, ChunkyPNG::Color::WHITE).save(second_path)
        first_preview, = run_command(image)
        second_preview, = run_command(second_path)
        arguments = [image, second].insert(separator_index, '--')
        stdout, stderr, status = run_command(*arguments, chdir: directory, 'POSIXLY_CORRECT' => '1')

        expect(status.exitstatus).to eq(0)
        expect(stderr).to be_empty
        expect(stdout).to eq("[1] #{image}\n#{first_preview}\n[2] #{second}\n#{second_preview}")
      end
    end
  end

  it 'escapes control characters and invalid bytes in batch labels', if: RUBY_PLATFORM.include?('linux') do
    Dir.mktmpdir do |directory|
      path = File.join(directory, "preview\e\n\xff.png".b)
      File.binwrite(path, File.binread(image))
      stdout, stderr, status = run_command(path, image, 'LC_ALL' => 'C.UTF-8')

      expect(status).to be_success
      expect(stderr).to be_empty
      expect(stdout.lines.first).to eq("[1] #{directory}/preview\\x1B\\x0A\\xFF.png\n")
    end
  end

  it 'escapes bidirectional controls in batch labels and diagnostics while preserving Unicode text' do
    missing = "café-صورة\u061C\u200E\u200F\u202A\u202B\u202C\u202D\u202E\u2066\u2067\u2068\u2069.png"
    escaped = 'café-صورة\u061C\u200E\u200F\u202A\u202B\u202C\u202D\u202E\u2066\u2067\u2068\u2069.png'
    stdout, stderr, status = run_command(missing, image)

    expect(status.exitstatus).to eq(1)
    expect(stdout.lines.first).to eq("[1] #{escaped}\n")
    expect(stderr).to eq("terminal_image: [1] #{escaped}: Not a regular file: \"#{escaped}\"\n")
  end

  it 'reports a failed input, renders the remaining previews, and exits unsuccessfully' do
    missing = 'missing-image.png'
    preview, = run_command(image)
    stdout, stderr, status = run_command(image, missing, image)

    expect(status.exitstatus).to eq(1)
    expect(stdout).to eq("[1] #{image}\n#{preview}\n[2] #{missing}\n\n[3] #{image}\n#{preview}")
    expect(stderr).to eq("terminal_image: [2] #{missing}: Not a regular file: #{missing.inspect}\n")
  end

  it 'renders a local path containing spaces through Sixel' do
    Dir.mktmpdir do |directory|
      path = File.join(directory, 'sample image.png')
      File.binwrite(path, File.binread(image))
      stdout, stderr, status = run_command(path, 'TERM_PROGRAM' => nil, 'RUBYOPT' => '-rbundler/setup')

      expect(stderr).to be_empty
      expect(status).to be_success
      expect(stdout).to start_with("\eP").and end_with("\e\\\n")
    end
  end

  it 'renders a local PNG with a non-UTF-8 filename under a UTF-8 locale', if: RUBY_PLATFORM.include?('linux') do
    Dir.mktmpdir do |directory|
      path = File.join(directory, "preview\xff.png".b)
      File.binwrite(path, File.binread(image))
      stdout, stderr, status = run_command(path, 'LC_ALL' => 'C.UTF-8')

      expect(stderr).to be_empty
      expect(status).to be_success
      expect(stdout).to start_with("\e]1337;File=inline=1;")
    end
  end

  it 'renders a local PNG through Kitty when requested' do
    stdout, stderr, status = run_command(image, 'TERM_PROGRAM' => nil, 'TERM' => 'xterm-kitty')

    expect(status).to be_success
    expect(stdout).to start_with("\e_Ga=T,f=100,t=d,q=2,")
    expect(stderr).to be_empty
  end

  def serve_response(response)
    TCPServer.open('127.0.0.1', 0) do |server|
      responder = Thread.new do
        client = server.accept
        begin
          client.each_line { |line| break if line == "\r\n" }
          client.write(response)
        ensure
          client.close
        end
      end

      begin
        yield "http://127.0.0.1:#{server.addr[1]}/sample.png"
      ensure
        responder.kill.join
      end
    end
  end

  def serve_image(&block)
    png = File.binread(image)
    headers = "HTTP/1.1 200 OK\r\nContent-Length: #{png.bytesize}\r\nConnection: close\r\n\r\n"
    serve_response(headers.b + png, &block)
  end

  it 'downloads and renders an HTTP image to stdout' do
    serve_image do |url|
      stdout, stderr, status = run_ansi_command('--size', '40x2', url.sub('http', 'HtTp'))
      expect(status).to be_success
      expect(stdout.gsub(/\e\[[0-9;]*m/, '').lines(chomp: true).map(&:length)).to eq([4, 4])
      expect(stderr).to be_empty
    end
  end

  it 'renders a local image and an HTTP image at the requested size with safe labels' do
    preview, = run_ansi_command('--size', '40x2', image)
    serve_image do |url|
      stdout, stderr, status = run_ansi_command('--size', '40x2', image, "#{url}?token=private-token#private-fragment")

      expect(status).to be_success
      expect(stderr).to be_empty
      expect(stdout).to eq("[1] #{image}\n#{preview}\n[2] #{url}\n#{preview}")
    end
  end

  {
    [] => /missing argument/,
    ['--unknown'] => /invalid option/,
    ['--size'] => /missing argument/,
    %w[--size 0x12 sample.png] => /positive columns and rows/,
    %w[--size 12x0 sample.png] => /positive columns and rows/,
    %w[--size 40 sample.png] => /invalid argument: --size COLSxROWS/,
    %w[--size 40x-2 sample.png] => /invalid argument: --size COLSxROWS/,
    ['missing-image.png'] => /Not a regular file/,
    ['hTtPs://example.com/invalid path.png'] => /Invalid image URL/
  }.each do |args, message|
    it "reports an error for #{args.inspect}" do
      stdout, stderr, status = run_command(*args)

      expect(status).not_to be_success
      expect(stdout).to be_empty
      expect(stderr).to match(message)
    end
  end

  it 'escapes control characters and invalid bytes in unknown options', if: RUBY_PLATFORM.include?('linux') do
    stdout, stderr, status = run_command("--bad\e[31m\n\xff".b, image, 'LC_ALL' => 'C.UTF-8')

    expect(status.exitstatus).to eq(1)
    expect(stdout).to be_empty
    expect(stderr).to eq(<<~USAGE)
      terminal_image: invalid option: --bad\\x1B[31m\\x0A\\xFF
      Usage: terminal_image [options] PATH_OR_URL [PATH_OR_URL ...]
    USAGE
  end

  ['--size', '--size='].each do |option|
    it "omits signed URLs passed as the value of #{option}" do
      url = 'https://user:private-password@example.com/image.png?token=private-token#private-fragment'
      args = option == '--size' ? [option, url] : ["#{option}#{url}"]
      stdout, stderr, status = run_command(*args)

      expect(status.exitstatus).to eq(1)
      expect(stdout).to be_empty
      expect(stderr).to include('invalid argument: --size COLSxROWS')
      expect(stderr).not_to match(/user|private-password|example\.com|token|private-fragment/)
    end
  end

  it 'omits credentials and tokens from malformed URL errors' do
    url = 'https://user:private-password@example.com/invalid path.png?token=private-token'
    stdout, stderr, status = run_command(url)

    expect(status.exitstatus).to eq(1)
    expect(stdout).to be_empty
    expect(stderr).to eq("terminal_image: Invalid image URL\n")
  end

  it 'redacts URL credentials from batch labels and errors and renders the next image' do
    url = 'https://user:private-password@example.com/image.png?token=private-token#private-fragment'
    label = '[1] https://example.com/image.png'
    preview, = run_command(image)
    stdout, stderr, status = run_command(url, image)

    expect(status.exitstatus).to eq(1)
    expect(stdout).to eq("#{label}\n\n[2] #{image}\n#{preview}")
    expect(stderr).to eq("terminal_image: #{label}: Expected an HTTP or HTTPS URL without userinfo\n")
  end

  it 'omits malformed URL details from batch labels and errors' do
    url = 'https://user:private-password@example.com/invalid path.png?token=private-token'
    preview, = run_command(image)
    stdout, stderr, status = run_command(url, image)

    expect(status.exitstatus).to eq(1)
    expect(stdout).to eq("[1] Invalid image URL\n\n[2] #{image}\n#{preview}")
    expect(stderr).to eq("terminal_image: [1] Invalid image URL: Invalid image URL\n")
  end

  [false, true].each do |batch|
    mode = batch ? 'batch' : 'single-image'
    it "reports HTTP status without the reason phrase in #{mode} mode" do
      query = 'token=private-token'
      headers = "HTTP/1.1 403 Denied /sample.png?#{query}\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
      serve_response(headers) do |url|
        args = ["#{url}?#{query}"]
        args << image if batch
        stdout, stderr, status = run_command(*args)

        expect(status.exitstatus).to eq(1)
        expect(stdout).not_to include('private-token')
        context = "[1] #{url}: " if batch
        expect(stderr).to eq("terminal_image: #{context}Image download failed (HTTP 403)\n")
      end
    end

    it "omits malformed HTTP status lines in #{mode} mode" do
      query = 'token=private-token'
      serve_response("Invalid /sample.png?#{query}\r\n\r\n") do |url|
        args = ["#{url}?#{query}"]
        args << image if batch
        stdout, stderr, status = run_command(*args)

        expect(status.exitstatus).to eq(1)
        preview, = run_command(image) if batch
        expect(stdout).to eq(batch ? "[1] #{url}\n\n[2] #{image}\n#{preview}" : '')
        context = "[1] #{url}: " if batch
        expect(stderr).to eq("terminal_image: #{context}Image download failed (invalid HTTP response)\n")
      end
    end
  end

  it 'rejects HTTP 206 even when the response contains a renderable PNG' do
    png = File.binread(image)
    headers = "HTTP/1.1 206 Partial Content\r\nContent-Length: #{png.bytesize}\r\nConnection: close\r\n\r\n"

    serve_response(headers.b + png) do |url|
      stdout, stderr, status = run_command(url)

      expect(status.exitstatus).to eq(1)
      expect(stdout).to be_empty
      expect(stderr).to eq("terminal_image: Image download returned HTTP 206 Partial Content\n")
    end
  end

  it 'reports the download limit when Content-Length exceeds 10 MiB by one byte' do
    limit = 10 * 1024 * 1024
    headers = "HTTP/1.1 200 OK\r\nContent-Length: #{limit + 1}\r\nConnection: close\r\n\r\n"

    serve_response(headers) do |url|
      stdout, stderr, status = run_command(url)

      expect(status.exitstatus).to eq(1)
      expect(stdout).to be_empty
      expect(stderr).to eq("terminal_image: Image download exceeds the #{limit}-byte limit\n")
    end
  end

  it 'reports byte counts and skips rendering when the body is shorter than Content-Length' do
    png = File.binread(image)
    expected = png.bytesize + 1
    headers = "HTTP/1.1 200 OK\r\nContent-Length: #{expected}\r\nConnection: close\r\n\r\n"

    serve_response(headers.b + png) do |url|
      stdout, stderr, status = run_command(url)

      expect(status.exitstatus).to eq(1)
      expect(stdout).to be_empty
      expect(stderr).to eq("terminal_image: Incomplete image download: received #{png.bytesize} of #{expected} bytes\n")
    end
  end

  it 'omits the signature from malformed redirect errors' do
    TCPServer.open('127.0.0.1', 0) do |server|
      responder = Thread.new do
        server.accept.tap do |client|
          client.each_line { |line| break if line == "\r\n" }
          client.write("HTTP/1.1 302 Found\r\nLocation: /invalid path.png?signature=private-signature\r\n" \
                       "Content-Length: 0\r\nConnection: close\r\n\r\n")
        ensure
          client.close
        end
      end

      begin
        stdout, stderr, status = run_command("http://127.0.0.1:#{server.addr[1]}/sample.png")
        expect(status.exitstatus).to eq(1)
        expect(stdout).to be_empty
        expect(stderr).to eq("terminal_image: Invalid HTTP redirect target\n")
      ensure
        responder.kill.join
      end
    end
  end

  it 'reports malformed proxy configuration without exposing credentials on stderr' do
    stdout, stderr, status = run_command('http://192.0.2.1/sample.png',
                                         'http_proxy' => 'http://proxy-user:placeholder-secret@proxy host:3128',
                                         'HTTP_PROXY' => nil, 'no_proxy' => '', 'NO_PROXY' => nil)

    expect(status.exitstatus).to eq(1)
    expect(stdout).to be_empty
    expect(stderr).to eq("terminal_image: Invalid HTTP proxy URL\n")
  end

  it 'reports an error for an invalid local image' do
    stdout, stderr, status = run_command(__FILE__)

    expect(status).not_to be_success
    expect(stdout).to be_empty
    expect(stderr).to include('Could not determine image dimensions')
  end

  it 'escapes control characters in ANSI fallback errors' do
    Dir.mktmpdir do |directory|
      File.symlink(Bundler.which('git'), File.join(directory, 'git'))
      path = File.join(directory, 'truncated.png')
      File.binwrite(path, File.binread(image, 33) + [0].pack('N') + "\e\n\x7F\x9B".b)
      stdout, stderr, status = run_command(path, 'TERM_PROGRAM' => nil, 'PATH' => directory)

      expect(status.exitstatus).to eq(1)
      expect(stdout).to be_empty
      expect(stderr).to eq("terminal_image: Unknown critical PNG chunk \\x1B\\x0A\\x7F\\x9B\n")
    end
  end

  it 'escapes invalid bytes and control characters in a UTF-8 error message' do
    Dir.mktmpdir do |directory|
      preload = File.join(directory, 'render_error.rb')
      File.write(preload, <<~'RUBY')
        require 'terminal_image'

        def TerminalImage.show(*)
          raise ArgumentError, "Invalid preview: café\xFF\xFE\u009B"
        end
      RUBY
      rubyopt = [ENV['RUBYOPT'], "-r#{preload}"].compact.join(' ')
      stdout, stderr, status = run_command(image, 'RUBYOPT' => rubyopt)

      expect(status.exitstatus).to eq(1)
      expect(stdout).to be_empty
      expect(stderr).to eq("terminal_image: Invalid preview: café\\xFF\\xFE\\x9B\n")
    end
  end

  it 'reports a PNG checksum error after streaming ANSI output and continues the batch' do
    Dir.mktmpdir do |directory|
      corrupt = File.join(directory, 'corrupt.png')
      valid = File.join(directory, 'valid.png')
      blob = ChunkyPNG::Image.new(2, 2, ChunkyPNG::Color::WHITE).to_blob
      crc_byte = blob.rindex('IEND') - 5
      blob.setbyte(crc_byte, blob.getbyte(crc_byte) ^ 1)
      File.binwrite(corrupt, blob)
      ChunkyPNG::Image.new(1, 1, ChunkyPNG::Color::WHITE).save(valid)

      stdout, stderr, status = run_ansi_command(corrupt, valid)

      expect(status.exitstatus).to eq(1)
      expect(stderr).to eq("terminal_image: [1] #{corrupt}: CRC mismatch for IDAT chunk\n")
      expect(stdout.gsub(/\e\[[0-9;]*m/, '')).to eq("[1] #{corrupt}\n▀▀\n\n[2] #{valid}\n▀\n")
    end
  end

  it 'leaves a blank line after Kitty writes a frame and the next read fails' do
    Dir.mktmpdir do |directory|
      preload = File.join(directory, 'kitty_read_error.rb')
      File.write(preload, <<~'RUBY')
        require 'terminal_image'

        module FailFirstPreview
          def show(file, output)
            unless @started
              @started = true
              def file.read(*)
                raise IOError, 'Image read failed' if pos.positive?

                super(3)
              end
            end
            super
          end
        end
        TerminalImage::KittyEncoder.singleton_class.prepend(FailFirstPreview)
      RUBY
      rubyopt = [ENV['RUBYOPT'], "-r#{preload}"].compact.join(' ')
      stdout, stderr, status = run_command(image, image, 'TERM' => 'xterm-kitty', 'RUBYOPT' => rubyopt)

      expect(status.exitstatus).to eq(1)
      expect(stderr).to eq("terminal_image: [1] #{image}: Image read failed\n")
      expect(stdout).to start_with("[1] #{image}\n\e_Ga=T,f=100,t=d,q=2,m=1;iVBO\e\\\n\n[2] #{image}\n\e_G")
    end
  end

  it 'leaves a blank line after a failed Sixel preview with partial output' do
    Dir.mktmpdir do |directory|
      converter = File.join(directory, 'img2sixel')
      File.write(converter, <<~'SH')
        #!/bin/sh
        if [ -f "$0.started" ]; then
          printf '\033Pq@\033\\'
        else
          : > "$0.started"
          printf '\033Pq?\033\\'
          exit 1
        fi
      SH
      File.chmod(0o755, converter)
      env = { 'TERM_PROGRAM' => nil, 'PATH' => "#{directory}:#{ENV['PATH']}" }
      stdout, stderr, status = run_command(image, image, image, **env)

      expect(status.exitstatus).to eq(1)
      expect(stderr).to include("[1] #{image}: img2sixel could not convert the image")
      expect(stdout).to eq("[1] #{image}\n\ePq?\e\\\n\n[2] #{image}\n\ePq@\e\\\n\n[3] #{image}\n\ePq@\e\\\n")
    end
  end

  it 'reports an error when Sixel cannot render an image' do
    stdout, stderr, status = run_command(__FILE__, 'TERM_PROGRAM' => nil)

    expect(status).not_to be_success
    expect(stdout).to be_empty
    expect(stderr).to match(/img2sixel could not convert the image.*exit \d+/)
  end
end
