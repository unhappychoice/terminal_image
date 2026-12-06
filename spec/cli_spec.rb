# frozen_string_literal: true

require 'open3'
require 'rbconfig'
require 'socket'
require 'tmpdir'

RSpec.describe 'terminal_image command' do
  let(:executable) { File.expand_path('../exe/terminal_image', __dir__) }
  let(:image) { File.expand_path('files/sample.png', __dir__) }

  def run_command(*args, **env)
    terminal_env = { 'TERM_PROGRAM' => 'iTerm.app', 'TERM' => 'xterm', 'TMUX' => nil, 'STY' => nil }
    # A new session keeps IO.console from opening the parent terminal.
    Open3.capture3(terminal_env.merge(env), RbConfig.ruby, '-e', 'Process.setsid; exec(*ARGV)', '--',
                   RbConfig.ruby, executable, *args)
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
    expect(stdout).to include('Usage: terminal_image', '--size COLSxROWS')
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

  it 'renders a local path containing spaces through Sixel' do
    Dir.mktmpdir do |directory|
      path = File.join(directory, 'sample image.png')
      File.binwrite(path, File.binread(image))
      stdout, stderr, status = run_command(path, 'TERM_PROGRAM' => nil)

      expect(status).to be_success
      expect(stdout).to start_with("\eP")
      expect(stderr).to be_empty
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

  it 'downloads and renders an HTTP image to stdout' do
    TCPServer.open('127.0.0.1', 0) do |server|
      png = File.binread(image)
      responder = Thread.new do
        client = server.accept
        begin
          client.each_line { |line| break if line == "\r\n" }
          client.write("HTTP/1.1 200 OK\r\nContent-Length: #{png.bytesize}\r\nConnection: close\r\n\r\n", png)
        ensure
          client.close
        end
      end

      begin
        stdout, stderr, status = run_ansi_command('--size', '40x2', "HtTp://127.0.0.1:#{server.addr[1]}/sample.png")
        expect(status).to be_success
        expect(stdout.gsub(/\e\[[0-9;]*m/, '').lines(chomp: true).map(&:length)).to eq([4, 4])
        expect(stderr).to be_empty
      ensure
        responder.kill.join
      end
    end
  end

  {
    [] => /missing argument/,
    %w[first.png second.png] => /expected exactly one path or URL/,
    ['--unknown'] => /invalid option/,
    ['--size'] => /missing argument/,
    %w[--size 0x12 sample.png] => /positive columns and rows/,
    %w[--size 12x0 sample.png] => /positive columns and rows/,
    %w[--size 40 sample.png] => /invalid argument/,
    %w[--size 40x-2 sample.png] => /invalid argument/,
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

  it 'omits credentials and tokens from malformed URL errors' do
    url = 'https://user:private-password@example.com/invalid path.png?token=private-token'
    stdout, stderr, status = run_command(url)

    expect(status.exitstatus).to eq(1)
    expect(stdout).to be_empty
    expect(stderr).to eq("terminal_image: Invalid image URL\n")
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
      expect(stderr).to eq("terminal_image: Couldn't read 4 bytes from PNG chunk \\x1B\\x0A\\x7F\\x9B.\n")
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

  it 'reports an error when Sixel cannot render an image' do
    stdout, stderr, status = run_command(__FILE__, 'TERM_PROGRAM' => nil)

    expect(status).not_to be_success
    expect(stdout).to be_empty
    expect(stderr).to match(/img2sixel could not convert the image.*exit \d+/)
  end
end
