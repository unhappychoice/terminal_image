# frozen_string_literal: true

require 'terminal_image'

RSpec.describe TerminalImage::PngConverter do
  it 'rejects BMP before looking for ImageMagick' do
    expect(TerminalImage::ExecutableDiscovery).not_to receive(:candidates)

    expect { described_class.prepare(StringIO.new, type: :bmp, bounds: [80, nil]) }
      .to raise_error(TerminalImage::UnsupportedFormat,
                      'The ANSI fallback supports only PNG, JPEG, GIF, and WebP images')
  end

  it 'advertises a newly registered format before looking for ImageMagick' do
    stub_const('TerminalImage::PngConverter::DECODERS', described_class::DECODERS.merge(bmp: 'BMP'))
    expect(TerminalImage::ExecutableDiscovery).not_to receive(:candidates)

    expect { described_class.prepare(StringIO.new, type: :svg, bounds: [80, nil]) }
      .to raise_error(TerminalImage::UnsupportedFormat,
                      'The ANSI fallback supports only PNG, JPEG, GIF, WebP, and BMP images')
  end

  def write_converter(directory, script, name: 'magick')
    path = File.join(directory, name)
    File.write(path, "#!#{RbConfig.ruby}\n#{script}")
    File.chmod(0o755, path)
    path
  end

  def convert_with_policy(file, decoder:, command:, executable:, target:)
    probe = described_class.send(:policy_probe, executable)
    TerminalImage::ImageMagickPolicy.with_verified_policy(probe) do |env|
      converter = [command, executable, env]
      described_class.send(:convert, file, decoder:, converter:, dimensions: target, bounds: target) do |stdout|
        IO.copy_stream(stdout, StringIO.new)
      end
    end
  end

  let(:executable) { described_class.send(:with_verified_converter) { |_command, path| path } }

  describe 'conversion input' do
    it 'checks the WebP canvas limit before probing EXIF orientation' do
      stub_const('TerminalImage::RasterLimit::MAX_PIXELS', 1199)
      expect(described_class).not_to receive(:pipe)

      File.open('spec/files/orientation-6.webp', 'rb') do |file|
        expect { described_class.prepare(file, type: :webp, bounds: [30, 30]) }
          .to raise_error(TerminalImage::ImageTooLarge)
      end
    end

    it 'shares the conversion deadline with the WebP orientation check' do
      file = StringIO.new(File.binread('spec/files/orientation-6.webp'))
      allow(described_class).to receive(:with_verified_converter).and_yield('magick', 'magick', {})
      allow(Process).to receive(:clock_gettime).and_call_original
      allow(Process).to receive(:clock_gettime).with(Process::CLOCK_MONOTONIC).and_return(1, 4)
      success = instance_double(Process::Status, success?: true)
      expect(described_class).to receive(:pipe).with(anything, 10, input: file, env: {}).and_return(['20 60', success])
      expect(described_class).to receive(:pipe).with(anything, 7, input: file, env: {}).and_return(['png', success])

      described_class.prepare(file, type: :webp, bounds: [30, 30]) { |png| png.read }
    end

    [nil, [1, nil], [0, 8], [5, -1]].each do |dimensions|
      it "rejects dimensions #{dimensions.inspect} before conversion" do
        file = StringIO.new
        allow(FastImage).to receive(:size).with(file).and_return(dimensions)

        expect { described_class.prepare(file, type: :jpeg, bounds: [80, nil]) }
          .to raise_error(an_instance_of(TerminalImage::UnsupportedFormat), 'Could not determine image dimensions')
      end
    end

    it 'checks the full GIF canvas from byte zero before converting a small preview' do
      file = StringIO.new('GIF89a'.b + [10_000, 5001].pack('v2') + ("\0" * 3))
      file.pos = 4
      expect(FastImage).to receive(:size).with(have_attributes(pos: 0)).and_call_original
      expect(TerminalImage::PreviewSize).not_to receive(:fit)
      expect(described_class).not_to receive(:convert)

      expect { TerminalImage.encode(file, sixel: false, size: [1, 1]) }
        .to raise_error(TerminalImage::ImageTooLarge, /10000x5001/)
    end

    %w[jpeg webp].each do |decoder|
      it "builds #{decoder.upcase} arguments without reading the source" do
        file = StringIO.new
        expect(file).not_to receive(:read)

        described_class.send(:conversion_args, file, 'magick', decoder, [80, 80])
      end
    end

    { jpg: 'jpeg', gif: 'gif', webp: 'webp' }.each do |extension, decoder|
      it "sends the complete #{decoder.upcase} source from a nonzero position" do
        bytes = File.binread("spec/files/sample.#{extension}")
        file = StringIO.new(bytes)
        file.pos = 4

        Dir.mktmpdir do |directory|
          path = write_converter(directory, 'STDOUT.binmode.write(STDIN.binmode.read)')
          converter = ['magick', path, {}]
          described_class.send(:convert, file, decoder: decoder, converter: converter,
                                               dimensions: [80, 80], bounds: [80, 80]) do |stdout|
            expect(stdout.read).to eq(bytes)
          end
        end
      end
    end
  end

  describe 'conversion with ImageMagick' do
    before { skip 'ImageMagick is not installed' unless executable }

    %w[jpg gif webp].product([nil, [4, 2]]).each do |extension, size|
      it "renders the same ANSI #{extension} preview from byte 4 with size #{size.inspect}" do
        File.open("spec/files/sample.#{extension}", 'rb') do |file|
          preview = TerminalImage.encode(file, sixel: false, size: size)
          file.pos = 4
          expect(TerminalImage.encode(file, sixel: false, size: size)).to eq(preview)
          file.pos = 4
          expect { TerminalImage.show(file, sixel: false, size: size) }.to output("#{preview}\n").to_stdout
        end
      end
    end

    def image_input(*args)
      bytes, error, status = Open3.capture3(executable, *args, binmode: true)
      raise error unless status.success?

      StringIO.new(bytes)
    end

    %w[11x44 33x132].each do |dimensions|
      %w[png jpeg gif webp].each do |format|
        it "rounds the fitted width of a #{dimensions} #{format.upcase} up from 7.5 ANSI columns" do
          allow(TerminalImage::AnsiEncoder).to receive(:terminal_width).and_return(80)
          image = image_input('-size', dimensions, 'xc:red', "#{format}:-")

          rows = TerminalImage.encode(image, sixel: false, size: [80, 15]).lines
          expect(rows.map { |row| row.count('▀') }).to eq([8] * 15)
        end
      end
    end

    it 'fits a 60x20 WebP with EXIF Orientation 6 after rotating it' do
      File.open('spec/files/orientation-6.webp', 'rb') do |file|
        described_class.prepare(file, type: :webp, bounds: [30, 30]) do |png|
          expect(FastImage.size(png)).to eq([10, 30])
        end
      end
    end

    it 'shows and encodes the rotated WebP as 15 rows of 10 ANSI cells' do
      allow(TerminalImage::AnsiEncoder).to receive(:terminal_width).and_return(80)
      bytes = File.binread('spec/files/orientation-6.webp')
      options = { sixel: false, size: [30, 15] }

      encoded = TerminalImage.encode(StringIO.new(bytes), **options)
      expect(encoded.lines.map { |row| row.count('▀') }).to eq([10] * 15)
      expect { TerminalImage.show(StringIO.new(bytes), **options) }.to output("#{encoded}\n").to_stdout
    end

    it 'keeps the dimensions of a GIF narrower than the terminal' do
      File.open('spec/files/sample.gif', 'rb') do |file|
        described_class.prepare(file, type: :gif, bounds: [200]) do |png|
          expect(FastImage.type(png)).to eq(:png)
          expect(FastImage.size(png)).to eq([150, 150])
        end
      end
    end

    it 'samples a GIF to fit the height limit while preserving its aspect ratio' do
      File.open('spec/files/sample.gif', 'rb') do |file|
        described_class.prepare(file, type: :gif, bounds: [80, 10]) do |png|
          expect(FastImage.size(png)).to eq([10, 10])
        end
      end
    end

    it 'samples the logical canvas after placing the first GIF frame' do
      File.open('spec/files/offset-opaque.gif', 'rb') do |file|
        image = described_class.prepare(file, type: :gif, bounds: [5]) { |png| ChunkyPNG::Image.from_io(png) }
        green = ChunkyPNG::Color.rgb(0, 255, 0)
        red = ChunkyPNG::Color.rgb(255, 0, 0)

        expect([image.width, image.height]).to eq([5, 5])
        expect(image.pixels).to eq(([green] * 12) + [red] + ([green] * 12))
      end
    end

    it 'samples the first frame without blending its colors or transparency' do
      gif = image_input('-size', '8x6', 'xc:none', '-fill', 'red', '-draw', 'rectangle 0,0 3,5', 'xc:blue', 'gif:-')
      image = described_class.prepare(gif, type: :gif, bounds: [4]) { |png| ChunkyPNG::Image.from_io(png) }

      expect([image.width, image.height]).to eq([4, 3])
      red = ChunkyPNG::Color.rgb(255, 0, 0)
      expect(image.pixels.each_slice(4).map { |row| row.first(2) }).to eq([[red, red]] * 3)
      transparent = image.pixels.each_slice(4).flat_map { |row| row.last(2) }
      expect(transparent.map { |color| ChunkyPNG::Color.a(color) }).to eq([0] * 6)
    end

    it 'loads the bundled restrictions after conflicting host grants' do
      Dir.mktmpdir do |directory|
        host_policy = File.join(directory, 'policy.xml')
        File.write(host_policy, <<~XML)
          <policymap>
            <policy domain="delegate" rights="read|write|execute" pattern="*" />
            <policy domain="path" rights="read" pattern="@*" />
          </policymap>
        XML
        allow(TerminalImage::ExecutableDiscovery).to receive(:candidates).and_return([])
        allow(TerminalImage::ExecutableDiscovery).to receive(:candidates)
          .with(File.basename(executable)).and_return([executable])
        policy = TerminalImage::ImageMagickPolicy
        expect(policy).to receive(:policy_loaded_last?).and_wrap_original do |verify, output, bundled_policy|
          expect(output.index("Path: #{host_policy}")).to be < output.index("Path: #{bundled_policy}")
          verify.call(output, bundled_policy)
        end
        expect(Open3).to receive(:popen2).twice.and_wrap_original do |spawn, env, *args, **options, &block|
          spawn.call(env.merge('MAGICK_CONFIGURE_PATH' => directory), *args, **options, &block)
        end

        File.open('spec/files/sample.gif', 'rb') do |file|
          described_class.prepare(file, type: :gif, bounds: [10]) do |png|
            expect(FastImage.type(png)).to eq(:png)
          end
        end
      end
    end

    { jpg: 'jpeg', gif: 'gif', webp: 'webp' }.each do |extension, decoder|
      it "renders a #{decoder.upcase} fixture through the ANSI fallback with the conversion policy" do
        allow(ENV).to receive(:fetch).with('TERM_PROGRAM', nil).and_return(nil)
        allow(TerminalImage::Renderer).to receive(:which).and_call_original
        allow(TerminalImage::Renderer).to receive(:which).with('img2sixel').and_return(nil)
        allow(TerminalImage::AnsiEncoder).to receive(:terminal_width).and_return(4)
        allow(Open3).to receive(:popen2).and_call_original
        geometry = extension == :gif ? '4x4!>' : '4x3!>'
        canvas = extension == :gif ? %w[-background #ffffff -coalesce] : []
        expect(Open3).to receive(:popen2)
          .with(hash_including('HOME' => nil, 'XDG_CONFIG_HOME' => kind_of(String)), executable,
                *described_class::RESOURCE_LIMITS, "#{decoder}:-[0]", *canvas,
                '-auto-orient', '-sample', geometry, 'png:-', err: File::NULL)
          .and_call_original

        File.open("spec/files/sample.#{extension}", 'rb') do |file|
          expect(TerminalImage.encode(file)).to match(/\e\[38;2;.*▀/)
        end
      end
    end

    it 'passes an 80 by 80 PNG to the ANSI decoder for a 4000 by 4000 JPEG' do
      jpeg = image_input('-size', '4000x4000', 'xc:red', 'jpeg:-')
      allow(ENV).to receive(:fetch).and_call_original
      allow(ENV).to receive(:fetch).with('TERM_PROGRAM', nil).and_return(nil)
      allow(TerminalImage::Renderer).to receive(:which).and_call_original
      allow(TerminalImage::Renderer).to receive(:which).with('img2sixel').and_return(nil)
      allow(TerminalImage::AnsiEncoder).to receive(:terminal_width).and_return(80)
      expect(TerminalImage::PngDownsampler).to receive(:new).and_wrap_original do |build, stream, *bounds|
        header = stream.header_chunk
        expect([header.width, header.height]).to eq([80, 80])
        build.call(stream, *bounds)
      end

      TerminalImage.encode(jpeg)
    end

    [
      ['orientation-6.jpg', [1, 3], 'rotates a JPEG with EXIF Orientation 6 clockwise'],
      ['orientation-none.jpg', [3, 1], 'preserves the layout of a JPEG without EXIF orientation']
    ].each do |filename, dimensions, description|
      it description do
        image = File.open("spec/files/#{filename}", 'rb') do |jpeg|
          described_class.prepare(jpeg, type: :jpeg, bounds: [dimensions.first]) { |png| ChunkyPNG::Image.from_io(png) }
        end

        expect([image.width, image.height]).to eq(dimensions)
        expect(image.pixels).to eq([0, 128, 255].map { |gray| ChunkyPNG::Color.rgb(gray, gray, gray) })
      end
    end
  end

  describe 'ANSI converter selection' do
    let(:gif_bytes) { File.binread('spec/files/sample.gif') }
    let(:png_path) { File.expand_path('spec/files/sample.png') }

    around do |example|
      Dir.mktmpdir do |directory|
        @converter_directory = directory
        example.run
      end
    end

    before do
      allow(ENV).to receive(:[]).and_call_original
      allow(ENV).to receive(:[]).with('PATH').and_return(@converter_directory)
      allow(TerminalImage::AnsiEncoder).to receive(:terminal_width).and_return(4)
    end

    def write_policy_converter(name, probe:, conversion:)
      marker = File.join(@converter_directory, "#{name}.input")
      write_converter(@converter_directory, <<~RUBY, name: name)
        input = STDIN.binmode.read
        File.binwrite(#{marker.inspect}, input) unless input.empty?
        case ARGV
        when ['-version']
          puts 'Version: ImageMagick'
        when ['-list', 'policy']
          #{probe}
        else
          #{conversion}
        end
      RUBY
      marker
    end

    it 'spools 64 MiB to a seekable file with bounded reads and removes it after decoding' do
      allow(TerminalImage::ImageMagickPolicy).to receive(:policy_verified?).and_return(true)
      path = write_policy_converter('magick', probe: 'exit 1', conversion: <<~RUBY)
        chunk = 'x' * (1024 * 1024)
        64.times { STDOUT.write(chunk) }
      RUBY
      allow(IO).to receive(:copy_stream).and_call_original
      expect(IO).to receive(:copy_stream).with(kind_of(IO), kind_of(File)).and_call_original

      result = described_class.prepare(StringIO.new(gif_bytes), type: :gif, bounds: [4]) do |png|
        expect(png).to be_a(File)
        expect(png.pos).to eq(0)
        expect(png.size).to eq(64 * 1024 * 1024)
        png.seek(-1, IO::SEEK_END)
        expect(png.read(1)).to eq('x')
        png
      end
      expect(result).to be_closed
      expect(File).not_to exist(result.path)
      expect(File.binread(path)).to eq(gif_bytes)
    end

    it 'removes converted output when decoding fails' do
      allow(TerminalImage::ImageMagickPolicy).to receive(:policy_verified?).and_return(true)
      write_policy_converter('magick', probe: 'exit 1', conversion: "puts 'invalid'")
      output = nil
      expect do
        described_class.prepare(StringIO.new(gif_bytes), type: :gif, bounds: [4]) do |png|
          output = png
          raise 'decode failed'
        end
      end.to raise_error('decode failed')
      expect(output).to be_closed
      expect(File).not_to exist(output.path)
    end

    it 'renders a GIF with a non-ASCII temporary directory' do
      directory = File.join(@converter_directory, 'café')
      Dir.mkdir(directory)
      allow(Dir).to receive(:tmpdir).and_return(directory)
      conversion = "STDOUT.binmode.write(File.binread(#{png_path.inspect}))"
      write_policy_converter('magick', probe: <<~RUBY, conversion: conversion)
        puts 'Path: ' + File.join(ENV.fetch('XDG_CONFIG_HOME'), 'ImageMagick', 'policy.xml')
        puts 'Policy: Delegate rights: None pattern: *'
        puts 'Policy: Path rights: None pattern: @*'
      RUBY

      expect(TerminalImage.encode(StringIO.new(gif_bytes), sixel: false)).to match(/\e\[38;2;.*▀/)
    end

    it 'rejects an oversized policy even if the rules fit in the allowed prefix' do
      marker = write_policy_converter('magick', probe: <<~RUBY, conversion: 'exit 1')
        puts 'Path: ' + File.join(ENV.fetch('XDG_CONFIG_HOME'), 'ImageMagick', 'policy.xml')
        puts 'Policy: Delegate rights: None pattern: *'
        puts 'Policy: Path rights: None pattern: @*'
        print ' ' * #{described_class::PROBE_MAX_BYTES}
      RUBY

      expect { TerminalImage.encode(StringIO.new(gif_bytes), sixel: false) }
        .to raise_error(TerminalImage::UnsupportedFormat, /Could not verify/)
      expect(File).not_to exist(marker)
    end

    it 'renders a GIF with the later converter using the environment it verified' do
      rejected = write_policy_converter('magick', probe: 'exit 1', conversion: 'exit 1')
      verified_home = File.join(@converter_directory, 'verified-home')
      accepted = write_policy_converter('convert', probe: <<~RUBY, conversion: <<~CONVERSION)
        config_home = ENV.fetch('XDG_CONFIG_HOME')
        File.write(#{verified_home.inspect}, config_home)
        puts 'Path: ' + File.join(config_home, 'ImageMagick', 'policy.xml')
        puts 'Policy: Delegate rights: None pattern: *'
        puts 'Policy: Path rights: None pattern: @*'
      RUBY
        config_home = ENV.fetch('XDG_CONFIG_HOME')
        abort unless config_home == File.read(#{verified_home.inspect}) && ENV['HOME'].nil?
        abort unless File.file?(File.join(config_home, 'ImageMagick', 'policy.xml'))
        STDOUT.binmode.write(File.binread(#{png_path.inspect}))
      CONVERSION

      expect(executable).to eq(File.join(@converter_directory, 'convert'))
      expect(TerminalImage.encode(StringIO.new(gif_bytes), sixel: false)).to match(/\e\[38;2;.*▀/)
      expect(File).not_to exist(rejected)
      expect(File.binread(accepted)).to eq(gif_bytes)
      expect(File).not_to exist(File.read(verified_home))
    end

    it 'preserves the conversion timeout when ImageMagick exits before it can be killed' do
      executable = write_converter(@converter_directory, "puts 'Version: ImageMagick'")
      allow(TerminalImage::ImageMagickPolicy).to receive(:policy_verified?).and_return(true)
      output = nil
      allow(Tempfile).to receive(:create).and_wrap_original do |create, *args, &block|
        create.call(*args) do |png|
          output = png
          block.call(png)
        end
      end
      stdout = StringIO.new
      allow(IO).to receive(:copy_stream).and_call_original
      allow(IO).to receive(:copy_stream).with(stdout, kind_of(File)).and_raise(Timeout::Error)
      waiter = double('converter waiter', alive?: true, pid: 1234)
      allow(Open3).to receive(:popen2).and_call_original
      allow(Open3).to receive(:popen2).with(kind_of(Hash), executable, '-limit', any_args)
                                      .and_yield(StringIO.new, stdout, waiter)
      expect(Process).to receive(:kill).with('KILL', waiter.pid).and_raise(Errno::ESRCH)

      expect { TerminalImage.encode(StringIO.new(gif_bytes), sixel: false) }
        .to raise_error(TerminalImage::ConversionTimeout, 'magick conversion timed out after 10 seconds')
      expect(output).to be_closed
      expect(File).not_to exist(output.path)
    end

    it 'raises without sending image bytes when every candidate fails policy verification' do
      markers = %w[magick convert].map do |name|
        write_policy_converter(name, probe: "puts 'Path: [built-in]'", conversion: 'exit 1')
      end

      expect { TerminalImage.encode(StringIO.new(gif_bytes), sixel: false) }
        .to raise_error(TerminalImage::UnsupportedFormat, 'Could not verify the ImageMagick conversion policy')
      markers.each { |marker| expect(File).not_to exist(marker) }
    end

    it 'reports a policy setup error before probing the policy or converting the GIF' do
      write_policy_converter('magick', probe: 'exit 1', conversion: 'exit 1')
      executable = File.join(@converter_directory, 'magick')
      allow(ENV).to receive(:values_at).with('XDG_CONFIG_HOME', 'HOME').and_return([nil, nil])
      expect(Dir).to receive(:mktmpdir).with('terminal-image').and_raise(Errno::EACCES)
      expect(Open3).to receive(:popen2).with({}, executable, '-version', err: %i[child out]).once.and_call_original

      expect { TerminalImage.encode(StringIO.new(gif_bytes), sixel: false) }
        .to raise_error(TerminalImage::UnsupportedFormat, 'Could not verify the ImageMagick conversion policy')
    end
  end

  describe 'conversion policy errors' do
    it 'does not send image bytes when policy loading cannot be verified' do
      expect(described_class).to receive(:pipe)
        .with(['magick', '-list', 'policy'], described_class::PROBE_TIMEOUT, env: kind_of(Hash))
        .and_return(["Path: [built-in]\n", instance_double(Process::Status, success?: true)])
      expect(Open3).not_to receive(:popen2)

      expect do
        convert_with_policy(StringIO.new, decoder: 'gif', command: 'magick', executable: 'magick', target: [10, 10])
      end.to raise_error(TerminalImage::UnsupportedFormat, /Could not verify/)
    end

    it 'rejects a conflicting per-user policy before launching the converter' do
      Dir.mktmpdir do |directory|
        policy_directory = File.join(directory, 'ImageMagick')
        Dir.mkdir(policy_directory)
        File.write(File.join(policy_directory, 'policy.xml'), <<~XML)
          <policymap>
            <policy domain="path" rights="read" pattern="@*" stealth="true" />
          </policymap>
        XML
        allow(ENV).to receive(:values_at).with('XDG_CONFIG_HOME', 'HOME').and_return([directory, nil])
        expect(Open3).not_to receive(:popen2)

        expect do
          convert_with_policy(StringIO.new, decoder: 'gif', command: 'magick', executable: 'magick', target: [10, 10])
        end.to raise_error(TerminalImage::UnsupportedFormat, /Could not verify/)
      end
    end

    it 'reports a conversion launch failure after a successful policy probe and removes the policy directory' do
      Dir.mktmpdir do |directory|
        policy_path = File.join(directory, 'policy-directory')
        executable = write_converter(directory, <<~RUBY)
          abort 'Unexpected command' unless ARGV == ['-list', 'policy']
          config_home = ENV.fetch('XDG_CONFIG_HOME')
          File.write(#{policy_path.inspect}, config_home)
          File.unlink($PROGRAM_NAME)
          puts 'Path: ' + File.join(config_home, 'ImageMagick', 'policy.xml')
          puts 'Policy: Delegate rights: None pattern: *'
          puts 'Policy: Path rights: None pattern: @*'
        RUBY

        expect do
          convert_with_policy(StringIO.new, decoder: 'gif', command: 'magick', executable: executable, target: [80, 80])
        end.to raise_error(TerminalImage::UnsupportedFormat,
                           'magick conversion process failed (Errno::ENOENT)') { |error|
          expect(error.cause).to be_a(Errno::ENOENT)
        }
        expect(File).not_to exist(File.read(policy_path))
      end
    end

    it 'reports a policy verification error and removes the policy directory when the probe cannot start' do
      policy_directory = nil
      expect(Open3).to receive(:popen2).with(kind_of(Hash), 'magick', '-list', 'policy', err: File::NULL) do |env|
        policy_directory = env.fetch('XDG_CONFIG_HOME')
        expect(File).to exist(File.join(policy_directory, 'ImageMagick', 'policy.xml'))
        raise Errno::ENOENT, 'magick'
      end

      expect do
        convert_with_policy(StringIO.new, decoder: 'gif', command: 'magick', executable: 'magick', target: [80, 80])
      end.to raise_error(TerminalImage::UnsupportedFormat, 'Could not verify the ImageMagick conversion policy')
      expect(File).not_to exist(policy_directory)
    end

    it 'reports a policy setup error and removes the policy directory when the policy cannot be copied' do
      policy_directory = nil
      expect(FileUtils).to receive(:cp) do |_source, target|
        policy_directory = File.dirname(target, 2)
        raise Errno::EACCES, target
      end
      expect(Open3).not_to receive(:popen2)

      expect do
        convert_with_policy(StringIO.new, decoder: 'gif', command: 'magick', executable: 'magick', target: [80, 80])
      end.to raise_error(TerminalImage::UnsupportedFormat, 'Could not verify the ImageMagick conversion policy')
      expect(File).not_to exist(policy_directory)
    end
  end

  it 'reports a conversion failure when ImageMagick closes stdin before reading the image' do
    Dir.mktmpdir do |directory|
      write_converter(directory, <<~RUBY)
        if ARGV == ['-version']
          puts 'Version: ImageMagick'
        elsif ARGV == ['-list', 'policy']
          puts 'Path: ' + File.join(ENV.fetch('XDG_CONFIG_HOME'), 'ImageMagick', 'policy.xml')
          puts 'Policy: Delegate rights: None pattern: *'
          puts 'Policy: Path rights: None pattern: @*'
        else
          STDIN.close
          exit 1
        end
      RUBY
      allow(ENV).to receive(:[]).and_call_original
      allow(ENV).to receive(:[]).with('PATH').and_return(directory)
      allow(described_class).to receive(:probe_version).and_call_original
      write_converter(directory, "puts 'Version: ImageMagick'", name: 'convert')
      # The payload exceeds the pipe buffer, so closing stdin interrupts the write.
      image = StringIO.new(File.binread('spec/files/sample.gif').ljust(2 * 1024 * 1024, "\x00".b))

      expect { TerminalImage.encode(image, sixel: false) }
        .to raise_error(TerminalImage::UnsupportedFormat, 'magick could not convert the image to PNG')
      expect(described_class).not_to have_received(:probe_version).with(File.join(directory, 'convert'))
    end
  end

  describe 'subprocess deadlines' do
    it 'reaps an oversized version probe without waiting for EOF or its deadline' do
      stub_const('TerminalImage::PngConverter::PROBE_TIMEOUT', 10)
      Dir.mktmpdir do |directory|
        pid_path = File.join(directory, 'probe.pid')
        path = write_converter(directory, <<~RUBY)
          File.write(#{pid_path.inspect}, Process.pid)
          STDOUT.write('ImageMagick'.ljust(#{described_class::PROBE_MAX_BYTES + 1}))
          STDOUT.flush
          sleep 5
        RUBY

        Timeout.timeout(3, RuntimeError) { expect(described_class.send(:probe_version, path)).to be_nil }
        expect { Process.kill(0, File.read(pid_path).to_i) }.to raise_error(Errno::ESRCH)
      end
    end

    it 'reaps a stalled version probe while another executable is validated' do
      stub_const('TerminalImage::PngConverter::PROBE_TIMEOUT', 1)
      Dir.mktmpdir do |directory|
        pid_path = File.join(directory, 'probe.pid')
        stalled = write_converter(directory, <<~RUBY)
          File.write(#{pid_path.inspect}, Process.pid)
          sleep 5
        RUBY
        healthy = write_converter(directory, "warn 'Version: ImageMagick'\n", name: 'convert')

        first = Thread.new { described_class.send(:validated_image_magick?, stalled) }
        Timeout.timeout(3) { sleep 0.01 until File.size?(pid_path) }
        second = Thread.new { described_class.send(:validated_image_magick?, healthy) }

        expect(second.join(3)&.value).to be(true)
        expect(first.value).to be(false)
        expect { Process.kill(0, File.read(pid_path).to_i) }.to raise_error(Errno::ESRCH)
      ensure
        first&.join
        second&.join
      end
    end

    it 'reaps a stalled policy probe and rejects conversion before sending any image bytes' do
      stub_const('TerminalImage::PngConverter::PROBE_TIMEOUT', 1)
      Dir.mktmpdir do |directory|
        pid_path = File.join(directory, 'policy.pid')
        executable = write_converter(directory, <<~RUBY)
          abort 'Unexpected command' unless ARGV == ['-list', 'policy']
          abort 'Unexpected input' unless STDIN.read.empty?
          File.write(#{pid_path.inspect}, Process.pid)
          sleep 5
        RUBY
        expect(Open3).to receive(:popen2).with(kind_of(Hash), executable, '-list', 'policy', err: File::NULL)
                                         .once.and_call_original

        expect do
          convert_with_policy(StringIO.new('image contents'), decoder: 'gif', command: 'magick',
                                                              executable: executable, target: [80, 80])
        end.to raise_error(TerminalImage::UnsupportedFormat, /Could not verify/)
        expect { Process.kill(0, File.read(pid_path).to_i) }.to raise_error(Errno::ESRCH)
      end
    end

    it 'raises ConversionTimeout and reaps a converter stalled after consuming its input' do
      stub_const('TerminalImage::PngConverter::CONVERSION_TIMEOUT', 1)
      Dir.mktmpdir do |directory|
        pid_path = File.join(directory, 'conversion.pid')
        allow(TerminalImage::ImageMagickPolicy).to receive(:policy_verified?).and_return(true)
        executable = write_converter(directory, <<~RUBY)
          if ARGV == ['-version']
            puts 'Version: ImageMagick'
          else
            abort 'Missing input' unless STDIN.read == 'image contents'
            File.write(#{pid_path.inspect}, Process.pid)
            sleep 5
          end
        RUBY

        expect(described_class.send(:validated_image_magick?, executable)).to be(true)
        expect do
          Timeout.timeout(3) do
            convert_with_policy(StringIO.new('image contents'), decoder: 'gif', command: 'magick',
                                                                executable: executable, target: [80, 80])
          end
        end.to raise_error(TerminalImage::ConversionTimeout, /magick conversion timed out/)
        expect { Process.kill(0, File.read(pid_path).to_i) }.to raise_error(Errno::ESRCH)
      end
    end
  end

  describe '.validated_image_magick?' do
    it 'shares a pending probe and serves a cached executable while it is pending' do
      Dir.mktmpdir do |directory|
        stalled = write_converter(directory, '')
        healthy = write_converter(directory, "warn 'Version: ImageMagick'\n", name: 'convert')
        started = Queue.new
        release = Queue.new
        successful = instance_double(Process::Status, success?: true)
        allow(described_class).to receive(:pipe).and_call_original
        expect(described_class).to receive(:pipe).with([stalled, '-version'], anything, err: %i[child out]).once do
          started << true
          release.pop
          ['Another tool', successful]
        end
        expect(described_class.send(:validated_image_magick?, healthy)).to be(true)

        first = Thread.new { described_class.send(:validated_image_magick?, stalled) }
        Timeout.timeout(3) { started.pop }
        second = Thread.new { described_class.send(:validated_image_magick?, stalled) }
        Timeout.timeout(3) { Thread.pass until second.status == 'sleep' || !second.alive? }

        cached = Thread.new { described_class.send(:validated_image_magick?, healthy) }
        expect(cached.join(3)&.value).to be(true)
        release.close
        expect(first.value).to be(false)
        expect(second.value).to be(false)
      ensure
        release&.close
        [first, second, cached].compact.each(&:join)
      end
    end

    it 'probes an executable in the child while its parent is still probing it' do
      skip 'fork is unavailable' unless Process.respond_to?(:fork)

      Dir.mktmpdir do |directory|
        executable = write_converter(directory, "puts 'Version: ImageMagick'\n")
        parent_pid = Process.pid
        started = Queue.new
        release = Queue.new
        allow(described_class).to receive(:probe_version).and_wrap_original do |probe, path|
          if Process.pid == parent_pid
            started << true
            release.pop
          end
          probe.call(path)
        end

        parent_probe = Thread.new { described_class.send(:validated_image_magick?, executable) }
        Timeout.timeout(3) { started.pop }
        child_pid = Process.fork do
          exit! Timeout.timeout(3) { described_class.send(:validated_image_magick?, executable) }
        rescue Timeout::Error
          exit! false
        end

        _, status = Timeout.timeout(5) { Process.wait2(child_pid) }
        child_pid = nil
        expect(status).to be_success
      ensure
        if child_pid
          Process.kill('KILL', child_pid)
          Process.wait(child_pid)
        end
        release&.close
        parent_probe&.join
      end
    end

    it 'rejects an executable that disappears before its identity is checked' do
      Dir.mktmpdir do |directory|
        path = File.join(directory, 'magick')

        expect(Open3).not_to receive(:popen2)
        expect(described_class.send(:validated_image_magick?, path)).to be(false)
      end
    end
  end

  describe '.probe_version' do
    it 'accepts exactly the probe limit and rejects one extra byte on merged stderr' do
      Dir.mktmpdir do |directory|
        script = "STDERR.write('ImageMagick'.ljust(#{described_class::PROBE_MAX_BYTES}))"
        path = write_converter(directory, script)
        expect(described_class.send(:probe_version, path)).to be(true)

        write_converter(directory, script + "; STDERR.write('x')")
        expect(described_class.send(:probe_version, path)).to be_nil
      end
    end

    it 'accepts a command that reports ImageMagick' do
      allow(described_class).to receive(:pipe) { ["Version: ImageMagick 7.1.1\n", instance_double(Process::Status, success?: true)] }
      expect(described_class.send(:probe_version, 'convert')).to be(true)
    end

    it 'rejects another program with the same name' do
      allow(described_class).to receive(:pipe) { ['Invalid drive specification', instance_double(Process::Status, success?: false)] }
      expect(described_class.send(:probe_version, 'convert')).to be_nil
    end

    it 'rejects a command that cannot be run' do
      allow(described_class).to receive(:pipe).and_raise(Errno::ENOENT)
      expect(described_class.send(:probe_version, 'convert')).to be_nil
    end
  end
end
