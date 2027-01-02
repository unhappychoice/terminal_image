# frozen_string_literal: true

require 'terminal_image'
require 'open3'
require 'rbconfig'
require 'stringio'
require 'timeout'
require 'tmpdir'

RSpec.describe TerminalImage::SixelEncoder do
  it 'streams a complete Sixel preview through TerminalImage.show in a fresh Ruby process' do
    lib = File.expand_path('../../lib', __dir__)
    image = File.expand_path('../files/sample.png', __dir__)
    script = <<~'RUBY'
      require 'net/http'
      # FastImage loads HTTPS support, which can preload io/nonblock through OpenSSL.
      # The local image needs no HTTPS support.
      $LOADED_FEATURES << 'net/https.rb'
      require 'terminal_image'
      File.open(ARGV.fetch(0), 'rb') { |file| TerminalImage.show(file, sixel: true) }
    RUBY
    stdout, stderr, status = Open3.capture3({ 'RUBYOPT' => nil }, RbConfig.ruby,
                                            '-rbundler/setup', '-I', lib, '-e', script, image)

    expect(status).to be_success, stderr
    expect(stderr).to be_empty
    expect(stdout).to start_with("\eP").and end_with("\e\\\n")
  end

  describe 'fitted Sixel bands' do
    before do
      allow(TerminalImage::PreviewSize).to receive(:window_size).and_return([24, 80, 80, 24])
    end

    (1..8).each do |height|
      it "paints a #{height}x#{height} preview through encode and show" do
        size = [height, height]
        File.open('spec/files/sample.png', 'rb') do |file|
          encoded = TerminalImage.encode(file, sixel: true, size: size)
          expect { TerminalImage.show(file, sixel: true, size: size) }.to output("#{encoded}\n").to_stdout

          painted = encoded.sub(/"\d+;\d+;\d+;\d+/, '')
          expect(TerminalImage::SixelInputSize.read(StringIO.new(painted)).dimensions).to eq(size)
          next if height < 6

          reference, status = Open3.capture2('img2sixel', '-S', '-w', height.to_s, '-h', height.to_s,
                                             stdin_data: File.binread(file.path), binmode: true)
          expect(status).to be_success
          expect(encoded).to eq(reference)
        end
      end
    end
  end

  describe 'fragmented Sixel output' do
    {
      '3#0;2;0;0;0-#0F' => '3#0;2;0;0;0#0F',
      '3#0F-#1@' => '3#0F-#1@',
      '7#0;2;0;0;0-#0@' => '7#0;2;0;0;0-#0@'
    }.each do |raster, expected|
      it "preserves legitimate advances in #{raster} with one-byte reads" do
        header = %Q(\ePq"1;1;1;)
        input = StringIO.new("#{header}#{raster}\e\\")
        allow(input).to receive(:readpartial) { |_, buffer| input.read(1, buffer) }
        result = ''.b
        described_class.const_get(:SixelOutput).new(input).each_chunk { |chunk| result << chunk }

        expect(result).to eq("#{header}#{expected}\e\\")
      end
    end
  end

  context 'when the GIF logical canvas exceeds the source pixel limit' do
    let(:gif_path) { 'spec/files/offset-opaque.gif' }
    let(:url) { 'https://example.com/offset-opaque.gif' }

    before do
      stub_const('TerminalImage::RasterLimit::MAX_PIXELS', 99)
      allow(TerminalImage::Renderer).to receive(:which).with('img2sixel').and_return('/stub/img2sixel')
      allow(TerminalImage::PreviewSize).to receive(:window_size).and_return([24, 80, 80, 24])
      expect(Process).not_to receive(:spawn)
    end

    [nil, [1, 1]].product(%i[encode show]).each do |size, method|
      it "rejects the file before #{method} starts the converter with size #{size.inspect}" do
        File.open(gif_path, 'rb') do |file|
          file.pos = 3
          expect { TerminalImage.public_send(method, file, sixel: true, size: size) }
            .to raise_error(TerminalImage::ImageTooLarge, /10x10 exceeds the 99 pixel limit/)
          expect(file.pos).to eq(3)
        end
      end

      it "rejects the download before #{method}_url starts the converter with size #{size.inspect}" do
        allow(TerminalImage::URLDownload).to receive(:write) do |_, file, **|
          file.write(File.binread(gif_path))
        end

        expect { TerminalImage.public_send(:"#{method}_url", url, sixel: true, size: size) }
          .to raise_error(TerminalImage::ImageTooLarge, /10x10 exceeds the 99 pixel limit/)
      end
    end
  end

  it 'passes unrecognized input to the converter without measuring it for an unsized preview' do
    expect(FastImage).not_to receive(:size)
    command = [['img2sixel', 'img2sixel'], '-S']
    expect(described_class.const_get(:Converter)).to receive(:run).with(anything, command, nil)

    described_class::Backend.new('img2sixel').encode(StringIO.new('unknown'))
  end

  context 'when sizing relies on FastImage fallback dimensions' do
    let(:backend) { described_class::Backend.new('img2sixel') }
    let(:converter) { described_class.const_get(:Converter) }

    before do
      allow(FastImage).to receive(:type).and_return(:webp)
    end

    %i[encode show].each do |method|
      it "rejects oversized dimensions before fitting or converting via #{method}" do
        File.open('spec/files/sample.webp', 'rb') do |file|
          file.pos = 3
          allow(FastImage).to receive(:size).with(file).and_return([10_000, 6000])
          expect(TerminalImage::PreviewSize).not_to receive(:fit)
          expect(converter).not_to receive(:run)

          args = method == :show ? [file, StringIO.new] : [file]
          expect { backend.public_send(method, *args, [100, 60]) }
            .to raise_error(TerminalImage::ImageTooLarge, /10000x6000 exceeds the 50000000 pixel limit/)
          expect(file.pos).to eq(3)
        end
      end
    end

    it 'fits dimensions at the pixel limit and restores the file position' do
      File.open('spec/files/sample.webp', 'rb') do |file|
        file.pos = 3
        allow(FastImage).to receive(:size).with(file).and_return([10_000, 5000])
        command = [['img2sixel', 'img2sixel'], '-S', '-w', '100', '-h', '50']
        expect(converter).to receive(:run).with(file, command, nil)

        backend.encode(file, [100, 60])
        expect(file.pos).to eq(3)
      end
    end
  end

  context 'when the TGA raster exceeds the source pixel limit' do
    before do
      allow(TerminalImage::Renderer).to receive(:which).with('img2sixel').and_return('/stub/img2sixel')
      allow(TerminalImage::PreviewSize).to receive(:window_size).and_return([24, 80, 640, 384])
      expect(Process).not_to receive(:spawn)
    end

    [nil, [1, 1]].product(%i[encode show], [2, 10]).each do |size, method, type|
      it "rejects TGA type #{type} before #{method} starts the converter with size #{size.inspect}" do
        header = [0, 0, type, 0, 0, 0, 0, 0, 8000, 8000, 24, 0].pack('CCCvvCvvvvCC')
        source = StringIO.new(header)
        source.pos = 3

        expect { TerminalImage.public_send(method, source, sixel: true, size: size) }
          .to raise_error(TerminalImage::ImageTooLarge, /8000x8000 exceeds the 50000000 pixel limit/)
        expect(source.pos).to eq(3)
      end
    end
  end

  [nil, [1, 1]].each do |bounds|
    context "with long Sixel headers and bounds #{bounds.inspect}" do
      let(:backend) { described_class::Backend.new('img2sixel') }

      before do
        expect(TerminalImage::SixelInputSize).to receive(:read_header_parameters).once.and_call_original
      end

      it 'passes a file without header spaces directly to the converter' do
        Tempfile.create do |file|
          file.write("\eP#{'0' * (64 * 1024)}q~\e\\")
          expect(described_class.const_get(:Converter)).to receive(:run) do |input, _, _|
            expect(input).to equal(file)
            expect(input.pos).to eq(0)
          end

          backend.encode(file, bounds)
          expect(file.pos).to eq(file.size)
        end
      end

      [0, 1].each do |offset|
        it "removes only header spaces when q ends #{offset} bytes past a block boundary" do
          prefix = "\x90 0;\t".b
          padding = '0' * ((48 * 1024) + offset - prefix.bytesize - 2)
          raster = " ~\e\\ \xFF".b
          source = StringIO.new(prefix + padding + ' q' + raster)
          allow(source).to receive(:read).and_wrap_original do |read, length, *args|
            expect(length).to be <= 16 * 1024
            read.call(length, *args)
          end
          expect(described_class.const_get(:Converter)).to receive(:run) do |input, _, _|
            expect(input.read).to eq("\x900;\t".b + padding + 'q' + raster)
          end

          source.pos = 3
          backend.encode(source, bounds)
          expect(source.pos).to eq(3)
        end
      end
    end
  end

  context 'with a test converter' do
    around do |example|
      Dir.mktmpdir do |directory|
        @converter = File.join(directory, 'img2sixel')
        @pid_file = File.join(directory, 'pid')
        example.run
      end
    end

    before do
      stub_const('TerminalImage::SixelEncoder::CONVERSION_TIMEOUT', 1)
      allow(TerminalImage::Renderer).to receive(:which).with('img2sixel').and_return(@converter)
    end

    def expect_converter_cleanup
      pipes = []
      allow(IO).to receive(:pipe).and_wrap_original do |pipe, **options, &block|
        pipe.call(**options) do |reader, writer|
          pipes.push(reader, writer)
          block.call(reader, writer)
        end
      end
      reader_thread = nil
      allow(described_class.const_get(:Converter)).to receive(:diagnostic_excerpt).and_wrap_original do |read, error|
        reader_thread = Thread.current
        read.call(error)
      end

      yield

      expect(pipes).to all(be_closed)
      expect(reader_thread).to be_a(Thread)
      expect(reader_thread).not_to be_alive
    end

    %i[show encode].each do |method|
      it "bounds diagnostics and cleans up after #{method} fails with 64 MiB of stderr" do
        stub_const('TerminalImage::SixelEncoder::CONVERSION_TIMEOUT', 10)
        File.write(@converter, <<~RUBY)
          #!#{RbConfig.ruby}
          File.write(#{@pid_file.inspect}, Process.pid)
          abort 'Expected a pipe' unless STDERR.stat.pipe?
          chunk = 'x' * (64 * 1024)
          1024.times { STDERR.write(chunk) }
          exit 7
        RUBY
        File.chmod(0o755, @converter)

        expect(Tempfile).not_to receive(:create)
        expect_converter_cleanup do
          File.open('spec/files/sample.png', 'rb') do |file|
            expect { TerminalImage.public_send(method, file, sixel: true) }
              .to raise_error(TerminalImage::ConversionError, /exit 7.*: x{4096} \[truncated\]\z/)
          end
        end
        pid = Integer(File.read(@pid_file))
        expect { Process.wait(pid, Process::WNOHANG) }.to raise_error(Errno::ECHILD)
      end
    end

    it 'drains diagnostics while reading large converter output' do
      File.write(@converter, <<~RUBY)
        #!#{RbConfig.ruby}
        16.times do
          STDERR.write('x' * 65_536)
          STDOUT.write('?' * 65_536)
        end
      RUBY
      File.chmod(0o755, @converter)

      expect_converter_cleanup do
        expect(TerminalImage.encode(StringIO.new('image'), sixel: true)).to eq('?' * (1024 * 1024))
      end
    end

    it 'preserves short diagnostics and the exit status' do
      File.write(@converter, <<~RUBY)
        #!#{RbConfig.ruby}
        warn 'invalid image'
        exit 3
      RUBY
      File.chmod(0o755, @converter)

      expect { TerminalImage.encode(StringIO.new('image'), sixel: true) }
        .to raise_error(TerminalImage::ConversionError, /exit 3.*: invalid image\z/)
    end

    it 'preserves diagnostics exactly at the limit when the converter produces no output' do
      File.write(@converter, <<~RUBY)
        #!#{RbConfig.ruby}
        STDERR.write('x' * 4096)
      RUBY
      File.chmod(0o755, @converter)

      expect { TerminalImage.encode(StringIO.new('image'), sixel: true) }
        .to raise_error(TerminalImage::ConversionError, /exit 0.*: x{4096}\z/)
    end

    context 'with a retained output limit' do
      let(:url) { 'https://example.com/image.png' }
      let(:bytes) { "\x90q".b + ('?' * (16 * 1024)) + "\x9c".b }

      before do
        stub_const('TerminalImage::RetainedOutput::MAX_BYTES', bytes.bytesize - 1)
        allow(TerminalImage::URLDownload).to receive(:write) { |_, file, **| file.write('image') }
      end

      def write_converter(bytes, linger: false)
        File.write(@converter, <<~RUBY)
          #!#{RbConfig.ruby}
          File.write(#{@pid_file.inspect}, Process.pid)
          STDOUT.syswrite(#{bytes.dump})
          #{'sleep 5' if linger}
        RUBY
        File.chmod(0o755, @converter)
      end

      it 'preserves every binary byte at the limit across multiple reads' do
        stub_const('TerminalImage::RetainedOutput::MAX_BYTES', bytes.bytesize)
        write_converter(bytes)
        expect(TerminalImage.encode(StringIO.new('image'), sixel: true)).to eq(bytes)
      end

      %i[encode encode_url].each do |method|
        it "terminates and reaps the converter when #{method} exceeds the limit by one byte" do
          write_converter(bytes, linger: true)
          source = method == :encode ? StringIO.new('image') : url
          expect { TerminalImage.public_send(method, source, sixel: true) }
            .to raise_error(TerminalImage::ImageTooLarge, /Sixel output exceeds/)

          pid = Integer(File.read(@pid_file))
          expect { Process.kill(0, pid) }.to raise_error(Errno::ESRCH)
          expect { Process.wait(pid, Process::WNOHANG) }.to raise_error(Errno::ECHILD)
        end
      end

      %i[show show_url].each do |method|
        it "streams output beyond the limit for #{method}" do
          write_converter(bytes)
          source = method == :show ? StringIO.new('image') : url
          expect do
            $stdout.binmode
            TerminalImage.public_send(method, source, sixel: true)
          end.to output(bytes + "\n").to_stdout
        end
      end
    end

    def render_with_pipe_watchdog(destination)
      watchdog = Thread.new do
        sleep 3
        destination.close
      end
      described_class.render(StringIO.new('image'), @converter, destination)
    ensure
      watchdog.kill.join
    end

    it 'preserves the conversion timeout when img2sixel exits before it can be killed' do
      waiter = double('converter waiter', alive?: true, pid: 1234)
      allow(Process).to receive(:spawn).and_return(waiter.pid)
      allow(Process).to receive(:detach).with(waiter.pid).and_return(waiter)
      allow(waiter).to receive(:value).and_raise(described_class.const_get(:DeadlineExceeded))
      expect(Process).to receive(:kill).with('KILL', waiter.pid).and_raise(Errno::ESRCH)
      expect(waiter).to receive(:join)

      File.open('spec/files/sample.png', 'rb') do |file|
        expect { TerminalImage.encode(file, sixel: true) }
          .to raise_error(TerminalImage::ConversionError, /img2sixel conversion timed out/)
      end
    end

    it 'closes a partially written Sixel string when the destination becomes writable after the deadline' do
      File.write(@converter, <<~RUBY)
        #!#{RbConfig.ruby}
        File.write(#{@pid_file.inspect}, Process.pid)
        STDOUT.write("\\ePq" + '?' * (1024 * 1024))
      RUBY
      File.chmod(0o755, @converter)

      IO.pipe(binmode: true) do |reader, destination|
        partial_output = nil
        allow(destination).to receive(:wait_writable).and_wrap_original do |wait|
          wait.call
        ensure
          partial_output = reader.read_nonblock(1024 * 1024)
        end

        expect do
          render_with_pipe_watchdog(destination)
        end.to raise_error(TerminalImage::ConversionError, /img2sixel conversion timed out/)
        expect(partial_output).to match(/\A\ePq\?*\z/)
        expect(reader.read_nonblock(16)).to eq("\e\\")
        expect { Process.kill(0, Integer(File.read(@pid_file))) }.to raise_error(Errno::ESRCH)
      end
    end

    it 'raises the conversion timeout when a full destination cannot accept the terminator' do
      File.write(@converter, <<~RUBY)
        #!#{RbConfig.ruby}
        STDOUT.write("\\ePq" + '?' * (1024 * 1024))
      RUBY
      File.chmod(0o755, @converter)

      IO.pipe(binmode: true) do |reader, destination|
        expect do
          render_with_pipe_watchdog(destination)
        end.to raise_error(TerminalImage::ConversionError, /img2sixel conversion timed out/)

        expect(destination).not_to be_closed
        destination.close
        expect(reader.read).to match(/\A\ePq\?+\z/)
      end
    end

    {
      'before writing output' => ['', ''],
      'after writing partial text' => ["STDOUT.syswrite('partial')", 'partial'],
      'after opening a Sixel string' => ['STDOUT.syswrite("\ePq")', "\ePq\e\\"],
      'after closing stdout' => ['STDOUT.close', '']
    }.each do |scenario, (action, streamed_output)|
      %i[encode show].each do |method|
        it "times out and reaps the child for #{method} #{scenario}" do
          File.write(@converter, <<~RUBY)
            #!#{RbConfig.ruby}
            File.write(#{@pid_file.inspect}, Process.pid)
            #{action}
            sleep 5
          RUBY
          File.chmod(0o755, @converter)

          expected_output = method == :show ? streamed_output : ''
          expect do
            File.open('spec/files/sample.png', 'rb') do |file|
              file.pos = 4
              expect_converter_cleanup do
                expect do
                  Timeout.timeout(3) { TerminalImage.public_send(method, file, sixel: true) }
                end.to raise_error(TerminalImage::ConversionError, /img2sixel conversion timed out/)
              end
              expect(file.pos).to eq(4)
            end
          end.to output(expected_output).to_stdout

          pid = Integer(File.read(@pid_file))
          expect { Process.kill(0, pid) }.to raise_error(Errno::ESRCH)
        end
      end
    end

    {
      'exits successfully without output' => ['', 0, ''],
      'fails before writing output' => ['', 1, ''],
      'fails with an open Sixel string' => ["\eP0;0q?", 1, "\eP0;0q?\e\\"],
      'fails after a complete Sixel string' => ["\ePq?\e\\", 1, "\ePq?\e\\"],
      'succeeds without a newline' => ["\ePq?\e\\", 0, "\ePq?\e\\\n"],
      'succeeds with a newline' => ["\ePq?\e\\\n", 0, "\ePq?\e\\\n"]
    }.each do |scenario, (bytes, status, expected_output)|
      it "validates buffered output and preserves stdout framing when the converter #{scenario}" do
        File.write(@converter, <<~RUBY)
          #!#{RbConfig.ruby}
          STDOUT.syswrite(#{bytes.dump})
          exit #{status}
        RUBY
        File.chmod(0o755, @converter)

        encode = -> { TerminalImage.encode(StringIO.new('image'), sixel: true) }
        show = -> { TerminalImage.show(StringIO.new('image'), sixel: true) }
        if status.zero? && !bytes.empty?
          expect(encode.call).to eq(bytes)
          expect(&show).to output(expected_output).to_stdout
        else
          expect(&encode).to raise_error(TerminalImage::ConversionError, /could not convert/)
          expect(&show).to raise_error(TerminalImage::ConversionError, /could not convert/)
            .and output(expected_output).to_stdout
        end
      end
    end
  end

  describe 'Sixel stream framing' do
    {
      'split introducer' => [["\e", 'Pq?'], "\e\\"],
      'split terminator' => [["\ePq?\e", '\\'], ''],
      'partial terminator' => [["\ePq?\e"], '\\'],
      '8-bit introducer' => [["\x90q?".b], "\e\\"],
      '8-bit terminator' => [["\x90q?\x9c".b], ''],
      'cancelled sequence' => [["\ePq?\x18"], ''],
      'second open sequence' => [["\ePq?\e\\\ePq?"], "\e\\"]
    }.each do |scenario, (chunks, suffix)|
      it "closes only the remaining open string after a #{scenario}" do
        destination = StringIO.new(''.b)
        stream = described_class.const_get(:SixelStream).new(destination)
        chunks.each { |chunk| stream.write(chunk) }

        expect(destination.string).to eq(chunks.join)
        stream.close_sequence
        expect(destination.string).to eq(chunks.join + suffix)
      end
    end
  end

  describe '.write_pbm_as_pgm' do
    it 'avoids per-row allocations when expanding padded blocks' do
      source = StringIO.new("\xaa".b * 10_000)
      buffer = StringIO.new(''.b)

      before = GC.stat(:total_allocated_objects)
      described_class.send(:write_pbm_as_pgm, source, buffer, 7, 10_000)
      allocated = GC.stat(:total_allocated_objects) - before

      expect(allocated).to be < 1_000
    end

    [[7, 2050, 3], [8, 2050, 3], [9, 2050, 5], [8193, 2, 4]].each do |width, height, blocks|
      it "converts #{width}-pixel rows in bounded blocks and ignores padding" do
        row_bytes = width.ceildiv(8)
        packed_pair = "\x80".b.ljust(row_bytes, "\0") + ("\xff".b * row_bytes)
        source = StringIO.new(packed_pair * (height / 2))
        buffer = StringIO.new(''.b)
        allow(source).to receive(:read).and_call_original
        allow(buffer).to receive(:write).and_call_original

        described_class.send(:write_pbm_as_pgm, source, buffer, width, height)

        pair = "\0".b.ljust(width, "\xff".b) + ("\0" * width)
        expect(buffer.string).to eq("P5\n#{width} #{height}\n255\n".b + (pair * (height / 2)))
        expect(source).to have_received(:read).exactly(blocks).times
        expect(buffer).to have_received(:write).exactly(blocks + 1).times
      end
    end
  end

  describe 'binary PNM metadata' do
    it 'preserves the raster offset after a maximum padded across multiple blocks' do
      prefix = "P6\n1 1\n#{'0' * 8192}255\n"
      header = TerminalImage.const_get(:PNMHeader).read(StringIO.new(prefix + " #\0"))

      expect(header.maximum).to eq(255)
      expect(header.raster_position).to eq(prefix.bytesize)
    end

    it 'normalizes the raster using the header read during inspection' do
      source = StringIO.new("P5\n# comment\n1 1\n255\n#")
      expect(TerminalImage.const_get(:PNMHeader)).to receive(:read).once.and_call_original
      expect(described_class.const_get(:Converter)).to receive(:run) do |input, _, _|
        expect(input.read).to eq("P5\n1 1\n255\n#")
      end

      described_class::Backend.new('img2sixel').encode(source, [1, 1])
    end

    [['P5', 'PGM', 1], ['P6', 'PPM', 3]].each do |magic, name, channels|
      it "passes a canonical 8-bit #{magic} file directly to the converter" do
        Tempfile.create do |file|
          file.write("#{magic}\n1 1\n255\n" + ("#" * channels))
          expect(described_class.const_get(:Converter)).to receive(:run) do |input, _, _|
            expect(input).to equal(file)
            expect(input.pos).to eq(0)
          end

          described_class.render(file, '/stub/img2sixel', nil)
        end
      end

      [255, 256, 1000].each do |maximum|
        it "distinguishes #{magic} sample conversion from header rewriting at maximum #{maximum}" do
          parser = TerminalImage.const_get(:PNMHeader)
          canonical = parser.read(StringIO.new("#{magic}\n2 1\n#{maximum}\n"))
          spaced = parser.read(StringIO.new("#{magic}\n# comment\n2\t1 #{maximum} "))

          expect(canonical.rewrite_header?).to be(false)
          expect(spaced.rewrite_header?).to be(true)
          expect(canonical.normalize?).to eq(maximum > 255)
          expect(spaced.normalize?).to be(true)
          [canonical, spaced].each do |header|
            expect(header.format_name).to eq(name)
            expect(header.channels).to eq(channels)
            expect(header.convert_samples?).to eq(maximum > 255)
          end
        end
      end
    end

    it 'requires expansion of a canonical packed bitmap' do
      header = TerminalImage.const_get(:PNMHeader).read(StringIO.new("P4\n9 2\n"))

      expect(header.raster).to eq(:packed)
      expect(header.convert_samples?).to be(true)
      expect(header.rewrite_header?).to be(false)
    end
  end

  describe '.pnm_dimensions' do
    it 'skips leading zeros across blocks without allocating a string per zero' do
      source = StringIO.new("P6\n#{'0' * 65_536}101 1\n255\n")
      before = GC.stat(:total_allocated_objects)
      dimensions = described_class.pnm_dimensions(source)
      allocated = GC.stat(:total_allocated_objects) - before

      expect(dimensions).to eq([101, 1])
      expect(allocated).to be < 4096
    end

    ['', '2147483648', '1x'].each do |suffix|
      it "rejects a zero-padded width ending in #{suffix.inspect}" do
        source = StringIO.new("P6\n#{'0' * 8192}#{suffix} 1\n255\n")

        expect(described_class.pnm_dimensions(source)).to be_nil
      end
    end

    it 'reads a one-mebibyte comment in blocks and restores the input position' do
      source = StringIO.new("P6\n##{'x' * (1024 * 1024)}\n1 1\n255\n\xff\0\0".b)
      source.pos = 5
      allow(source).to receive(:read).and_call_original

      expect(described_class.pnm_dimensions(source)).to eq([1, 1])
      expect(source).to have_received(:read).at_most(257).times
      expect(source.pos).to eq(5)
    end

    {
      'width' => ["P6\n", '1', "23# comment\n45 255\n"],
      'height' => ["P6\n123 ", '4', "5 255\n"],
      'bitmap height delimiter' => ["P4\n123 ", '45', "\n"],
      'maximum value' => ["P6\n123 45 ", '2', "55\n"],
      'maximum value delimiter' => ["P6\n123 45 ", '255', "\n"],
      'LF comment terminator' => ["P6\n#", 'comment', "\n123 45 255\n"],
      'CR comment terminator' => ["P6\n#", 'comment', "\r123 45 255\n"],
      'CRLF comment terminator' => ["P6\n#", "comment\r", "\n123 45 255\n"]
    }.each do |boundary, (prefix, before_boundary, after_boundary)|
      it "parses a #{boundary} at a block boundary and restores the input position" do
        padding = (prefix.end_with?('#') ? 'x' : ' ') * (4096 - prefix.bytesize - before_boundary.bytesize)
        source = StringIO.new(prefix + padding + before_boundary + after_boundary)
        source.pos = 7

        expect(described_class.pnm_dimensions(source)).to eq([123, 45])
        expect(source.pos).to eq(7)
      end
    end

    [
      "P61 1 255\n", "P6\n0 1 255\n", "P6\n1 2147483648 255\n",
      "P6\n1 1 0\n", "P6\n1 1 65536\n", "P6\n1 1 255", "P6\n# unterminated comment"
    ].each do |header|
      it "rejects #{header.inspect} and restores the input position" do
        source = StringIO.new(header)
        source.pos = 2

        expect(described_class.pnm_dimensions(source)).to be_nil
        expect(source.pos).to eq(2)
      end
    end
  end

  { nil => [8, 6], [1, 1] => [4, 3] }.each do |size, dimensions|
    it "renders a PSD within the source limit with size #{size.inspect}" do
      allow(TerminalImage::PreviewSize).to receive(:window_size).and_return([24, 80, 320, 96])
      header = '8BPS'.b + [1, 3, 6, 8, 8, 3].pack('nx6nNNnnx14')
      source = StringIO.new(header + ("\xff".b * 48) + ("\0" * 96))

      output = TerminalImage.encode(source, sixel: true, size: size)

      expect(output).to include(%("1;1;#{dimensions.join(';')}))
    end

    it "renders a JPEG within the source limit with size #{size.inspect}" do
      allow(TerminalImage::PreviewSize).to receive(:window_size).and_return([24, 80, 320, 96])

      output = File.open('spec/files/sample.jpg', 'rb') do |file|
        TerminalImage.encode(file, sixel: true, size: size)
      end

      expect(output).to include(%("1;1;#{dimensions.join(';')}))
    end
  end

  describe '.ppm_dimensions' do
    it 'reports only binary PPM dimensions' do
      expect(described_class.ppm_dimensions(StringIO.new("P6\n2 1\n255\n"))).to eq([2, 1])
      expect(described_class.ppm_dimensions(StringIO.new("P5\n2 1\n255\n"))).to be_nil
    end
  end

  it 'preserves the 8-bit maximum and copies only the declared raster after a space separator' do
    allow(TerminalImage::Renderer).to receive(:which).with('img2sixel').and_return('/stub/img2sixel')
    raster = " \t\n\r#\0\x7f".b
    source = StringIO.new("P5\n7 1\n127 ".b + raster + "trailing data")

    expect(described_class.const_get(:Converter)).to receive(:run) do |input, _, _|
      expect(input.read).to eq("P5\n7 1\n127\n".b + raster)
      'preview'
    end

    expect(TerminalImage.encode(source, sixel: true)).to eq('preview')
  end

  it 'normalizes a sized 16-bit PGM before passing it to the converter for resizing' do
    allow(TerminalImage::Renderer).to receive(:which).with('img2sixel').and_return('/stub/img2sixel')
    allow(TerminalImage::PreviewSize).to receive(:window_size).and_return([24, 80, 80, 24])
    image = "P5\n3 1\n1023\n".b + [0, 512, 1023].pack('n*')
    source = StringIO.new(image)
    source.pos = 3

    expect(described_class.const_get(:Converter)).to receive(:run) do |input, command, _|
      expect(input.read).to eq("P5\n3 1\n255\n\0\x80\xff".b)
      expect(command).to eq([['/stub/img2sixel', 'img2sixel'], '-S', '-w', '1', '-h', '1'])
      'preview'
    end

    expect(TerminalImage.encode(source, sixel: true, size: [1, 1])).to eq('preview')
    expect(source.pos).to eq(3)
  end

  [['P5', 1, 1000], ['P6', 3, 1023], ['P6', 3, 65_535]].each do |magic, channels, maximum|
    it "normalizes every 16-bit #{magic} sample across batches with maximum #{maximum}" do
      dimensions = '257 511'
      samples = (0..65_535).cycle.take(257 * 511 * channels)
      source = StringIO.new("#{magic}\n#{dimensions}\n#{maximum}\n".b + samples.pack('n*'))
      expected = samples.map { |sample| [sample * 255.0 / maximum, 255].min.round }.pack('C*')

      expect(described_class.const_get(:Converter)).to receive(:run) do |input, _, _|
        expect(input.read).to eq("#{magic}\n#{dimensions}\n255\n".b + expected)
      end

      described_class.render(source, '/stub/img2sixel', nil)
    end
  end

  describe 'P6 previews' do
    before do
      allow(TerminalImage::Renderer).to receive(:which).with('img2sixel').and_return('/stub/img2sixel')
      allow(TerminalImage::PreviewSize).to receive(:window_size).and_return([24, 80, 640, 384])
    end

    [nil, [2, 1]].product(%i[encode show]).each do |size, method|
      [255, 1023].each do |maximum|
        it "scans the header once for #{method} with size #{size.inspect} and maximum #{maximum}" do
          separator = maximum == 255 ? "\n" : "# maximum\n"
          header = "P6\n##{'x' * (1024 * 1024)}\n1 1\n#{maximum}#{separator}"
          raster = maximum == 255 ? "\n #".b : [1023, 512, 0].pack('n*')
          source = StringIO.new(header.b + raster)
          expected_input = "P6\n1 1\n255\n".b + (maximum == 255 ? raster : "\xff\x80\0".b)
          source.pos = 5
          header_reads = 0
          allow(source).to receive(:read).and_wrap_original do |read, *args|
            header_reads += 1 if source.pos.zero? && args.first == 4096
            read.call(*args)
          end
          expect(described_class.const_get(:Converter)).to receive(:run) do |input, command, destination|
            expect(input.read).to eq(expected_input)
            expect(command).to eq([['/stub/img2sixel', 'img2sixel'], '-S'])
            destination ? destination.puts('preview') : 'preview'
          end

          if method == :show
            expect { TerminalImage.show(source, sixel: true, size: size) }.to output("preview\n").to_stdout
          else
            expect(TerminalImage.encode(source, sixel: true, size: size)).to eq('preview')
          end
          expect(header_reads).to eq(1)
          expect(source.pos).to eq(5)
        end
      end

      it "reports a truncated raster for #{method} with size #{size.inspect} and restores the input position" do
        source = StringIO.new("P6\n1 1\n65535\n\xff\xff\0\0".b)
        source.pos = 3

        expect { TerminalImage.public_send(method, source, sixel: true, size: size) }
          .to raise_error(TerminalImage::ConversionError, 'Truncated 16-bit PPM raster')
        expect(source.pos).to eq(3)
      end
    end
  end

  %i[encode show].each do |method|
    it "restores the input position when #{method} times out reading a sized preview header" do
      allow(TerminalImage::Renderer).to receive(:which).with('img2sixel').and_return('unused')
      allow(TerminalImage::PreviewSize).to receive(:window_size).and_return([24, 80, 640, 384])
      source = StringIO.new("P6\n#".ljust(4096, 'x'))
      source.pos = 3
      expect(source).to receive(:read).with(4096).ordered.and_call_original
      expect(source).to receive(:read).with(4096).ordered.and_raise(described_class.const_get(:DeadlineExceeded))
      expect(Process).not_to receive(:spawn)

      expect do
        TerminalImage.public_send(method, source, sixel: true, size: [2, 1])
      end.to raise_error(TerminalImage::ConversionError, /img2sixel conversion timed out/)
        .and output('').to_stdout
      expect(source.pos).to eq(3)
    end
  end

  describe 'temporary converter input' do
    [
      ['16-bit PPM', "P6\n1 1\n65535\n\xff\xff\x80\0\0\0".b, "P6\n1 1\n255\n\xff\x80\0".b],
      ['spaced Sixel', "\eP 0; 1q ~\e\\".b, "\eP0;1q ~\e\\".b],
      ['unmodified StringIO', "P5\n1 1\n255\n\xff".b, "P5\n1 1\n255\n\xff".b]
    ].each do |format, bytes, expected|
      it "rewinds and removes the binary file for #{format}" do
        path = nil
        expect(described_class.const_get(:Converter)).to receive(:run) do |input, _, _|
          path = input.path
          expect(input).to be_binmode
          expect(input.pos).to eq(0)
          expect(input.read).to eq(expected)
          'preview'
        end

        expect(described_class.render(StringIO.new(bytes), '/stub/img2sixel', nil)).to eq('preview')
        expect(File.exist?(path)).to be(false)
      end
    end

    context 'when normalization fails' do
      let(:source) { StringIO.new("P6\n1 1\n65535\n".b) }

      before do
        allow(TerminalImage::Renderer).to receive(:which).with('img2sixel').and_return('unused')
        source.pos = 3
        expect(Tempfile).to receive(:create).once.and_wrap_original do |create, &block|
          create.call do |file|
            @normalized_path = file.path
            block.call(file)
          end
        end
        expect(Process).not_to receive(:spawn)
      end

      it 'removes the normalized tempfile after a truncated raster' do
        expect { TerminalImage.encode(source, sixel: true) }
          .to raise_error(TerminalImage::ConversionError, 'Truncated 16-bit PPM raster')
        expect(File.exist?(@normalized_path)).to be(false)
        expect(source.pos).to eq(3)
      end

      %i[encode show].each do |method|
        it "removes the normalized tempfile when #{method} times out reading the raster" do
          allow(source).to receive(:read).with(4096).and_call_original
          allow(source).to receive(:read).with(6).and_raise(described_class.const_get(:DeadlineExceeded))

          expect { TerminalImage.public_send(method, source, sixel: true) }
            .to raise_error(TerminalImage::ConversionError, /img2sixel conversion timed out/)
            .and output('').to_stdout
          expect(source).to have_received(:read).with(6)
          expect(File.exist?(@normalized_path)).to be(false)
          expect(source.pos).to eq(3)
        end
      end
    end
  end

  [nil, [2, 1]].each do |size|
    context "with preview size #{size.inspect}" do
      let(:options) { size ? { sixel: true, size: size } : { sixel: true } }
      let(:gif_path) { 'spec/files/looping.gif' }

      before do
        allow(TerminalImage::PreviewSize).to receive(:window_size).and_return([24, 80, 640, 384])
      end

      it 'rejects oversized painted bounds without reading the remaining Sixel blocks' do
        allow(TerminalImage::Renderer).to receive(:which).with('img2sixel').and_return('unused')
        source = StringIO.new("\ePq!9000~#{'-' * 999}~#{'?' * 2_000_000}\e\\")
        allow(source).to receive(:read).and_call_original
        expect(source).to receive(:read).with(16 * 1024, anything).once.and_call_original
        expect(Process).not_to receive(:spawn)

        expect { TerminalImage.encode(source, **options) }
          .to raise_error(TerminalImage::ImageTooLarge, /9000x6000 exceeds/)
      end

      {
        'Softimage PIC' => [0x5380f634, 'PICT', 8000, 8000].pack('Nx84a4nnx8'),
        'PSD' => '8BPS'.b + [1, 3, 8000, 8000, 8, 3].pack('nx6nNNnn'),
        'BMP' => 'BM'.b + [54, 0, 54, 40, 8000, 8000, 1, 24].pack('V6v2x24'),
        'BMP V3' => 'BM'.b + [70, 0, 70, 56, 8000, -8000, 1, 24].pack('V6v2x40'),
        'BMP V4' => 'BM'.b + [122, 0, 122, 108, 8000, 8000, 1, 24].pack('V6v2x92'),
        'BMP V5' => 'BM'.b + [138, 0, 138, 124, 8000, -8000, 1, 24].pack('V6v2x108'),
        'P1' => "P1\n8000 8000\n",
        'P2' => "P2\n8000 8000\n255\n",
        'P3' => "P3\n8000 8000\n255\n",
        'P4' => "P4\n8000 8000\n",
        'Sixel raster attributes' => "\ePq\"1;1;8000;8000~\e\\",
        'Sixel painted bounds' => "\ePq\"1;1;1;1!8000~#{'-' * 1333}A\e\\"
      }.each do |format, data|
        %i[encode show].each do |method|
          it "rejects oversized #{format} before fitting or converting via #{method}" do
            allow(TerminalImage::Renderer).to receive(:which).with('img2sixel').and_return('unused')
            source = StringIO.new(data.b)
            source.pos = 3
            expect(TerminalImage::PreviewSize).not_to receive(:fit)
            expect(described_class).not_to receive(:with_converter_input)

            expect { TerminalImage.public_send(method, source, **options) }
              .to raise_error(TerminalImage::ImageTooLarge, /8000x8000 exceeds the 50000000 pixel limit/)
            expect(source.pos).to eq(3)
          end
        end
      end

      {
        'V3' => [56, 24],
        'V3 (top-down)' => [56, -24],
        'V4' => [108, 24],
        'V5' => [124, 24]
      }.each do |version, (dib_size, height)|
        it "renders BMP #{version} at the expected dimensions without relying on FastImage" do
          pixels = "\x00\x00\xff".b * (32 * 24)
          offset = 14 + dib_size
          header = 'BM'.b + [offset + pixels.bytesize, 0, offset, dib_size, 32, height, 1, 24].pack('V6v2')
          source = StringIO.new(header.ljust(offset, "\0") + pixels)
          source.pos = 3
          expect(FastImage).not_to receive(:type)

          dimensions = size ? '16;12' : '32;24'
          expect(TerminalImage.encode(source, **options)).to include(%("1;1;#{dimensions}))
          expect(source.pos).to eq(3)
        end
      end

      {
        'P1' => "0 1\n",
        'P2' => "1023\n0 1023\n",
        'P3' => "1023\n0 0 0 1023 1023 1023\n",
        'P4' => "\x40"
      }.each do |magic, raster|
        it "renders an in-limit #{magic} image and restores the input position" do
          source = StringIO.new("#{magic}\n2 1\n#{raster}".b)
          source.pos = 3

          expect(TerminalImage.encode(source, **options)).to include('"1;1;2;1')
          expect(source.pos).to eq(3)
        end
      end

      %w[P5 P6].product([255, 65_535], %i[encode show]).each do |magic, maximum, method|
        it "rejects oversized #{magic} with maximum #{maximum} before fitting or converting via #{method}" do
          allow(TerminalImage::Renderer).to receive(:which).with('img2sixel').and_return('unused')
          prefix = "#{magic}\n#"
          dimensions = "\n8000 8000\n#{maximum}\n"
          header = prefix + ('x' * (4096 - prefix.bytesize - dimensions.bytesize)) + dimensions
          source = StringIO.new(header.b + "\xff\xff\0\0\0\0".b)
          source.pos = 3
          expect(source).to receive(:read).with(4096).once.and_call_original
          expect(TerminalImage::PreviewSize).not_to receive(:fit)
          expect(Tempfile).not_to receive(:create)
          expect(Process).not_to receive(:spawn)

          expect { TerminalImage.public_send(method, source, **options) }
            .to raise_error(TerminalImage::ImageTooLarge, /8000x8000 exceeds the 50000000 pixel limit/)
          expect(source.pos).to eq(3)
        end
      end

      [9, 16, 17].each do |width|
        it "renders #{width}-pixel PBM rows like the corresponding PGM regardless of padding" do
          white = '0' * width
          black = '1' * width
          rows = [white, black, "1#{white[1...-1]}1", "0#{black[1...-1]}0"] * 6
          samples = rows.join.chars.map { |bit| bit == '1' ? 0 : 255 }.pack('C*')
          expected = TerminalImage.encode(StringIO.new("P5\n#{width} 24\n255\n".b + samples), **options)

          %w[0 1].each do |padding|
            raster = rows.map { |row| [row.ljust(width.ceildiv(8) * 8, padding)].pack('B*') }.join
            source = StringIO.new("P4\n#{width} 24\n".b + raster)
            source.pos = 3

            expect(TerminalImage.encode(source, **options)).to eq(expected)
            expect { TerminalImage.show(source, **options) }.to output("#{expected}\n").to_stdout
            expect(source.pos).to eq(3)
          end
        end
      end

      it 'reports a truncated final PBM row and restores the input position' do
        source = StringIO.new("P4\n9 2\n\0\0\0".b)
        source.pos = 3

        expect { TerminalImage.encode(source, **options) }
          .to raise_error(TerminalImage::ConversionError, 'Truncated PBM raster')
        expect(source.pos).to eq(3)
      end

      { 'P5' => "\n\xff", 'P6' => " \t\n\xff\0\0" }.each do |magic, pixels|
        {
          'a space separator' => "\n32 32\n255 ",
          'an indented width' => "\n 32 32\n255\n",
          'dimensions and maximum on one line' => "\n32 32 255\n"
        }.each do |description, header|
          it "preserves #{magic} pixels with #{description} in encode and show" do
            raster = pixels.b * 512
            expected = TerminalImage.encode(StringIO.new("#{magic}\n32 32\n255\n".b + raster), **options)
            source = StringIO.new("#{magic}#{header}".b + raster)
            source.pos = 3

            expect(TerminalImage.encode(source, **options)).to eq(expected)
            expect(source.pos).to eq(3)
            expect { TerminalImage.show(source, **options) }.to output("#{expected.chomp}\n").to_stdout
            expect(source.pos).to eq(3)
          end
        end
      end

      %w[P5 P6].each do |magic|
        it "renders the same 8-bit #{magic} pixels with a comment between dimensions via encode and show" do
          channels = magic == 'P5' ? 1 : 3
          half_row = 16 * channels
          raster = (("\n".b * half_row) + ("\xff".b * half_row)) * 32
          plain = StringIO.new("#{magic}\n32 32\n255\n".b + raster)
          commented = StringIO.new("#{magic}\n32 # width\n32\n255\n".b + raster)
          commented.pos = 3

          expected = TerminalImage.encode(plain, **options)
          expect(TerminalImage.encode(commented, **options)).to eq(expected)
          expect(commented.pos).to eq(3)
          expect { TerminalImage.show(commented, **options) }.to output("#{expected.chomp}\n").to_stdout
          expect(commented.pos).to eq(3)
        end
      end

      it 'preserves dark, middle-gray, and bright regions of 16-bit binary PGM images' do
        preview = lambda do |maximum, middle, format|
          row = ([0] * 16) + ([middle] * 16) + ([maximum] * 16)
          raster = (row * 48).pack(format)
          TerminalImage.encode(StringIO.new("P5\n48 48\n#{maximum}\n".b + raster), **options)
        end

        eight_bit = preview.call(255, 128, 'C*')
        expect(eight_bit).to match(/#\d+;2;0;0;0(?:\D|\z)/)
        expect(eight_bit).to match(/#\d+;2;(4[5-9]|5[0-5]);\1;\1(?:\D|\z)/)
        expect(eight_bit).to match(/#\d+;2;(9\d|100);\1;\1(?:\D|\z)/)
        expect(preview.call(1023, 512, 'n*')).to eq(eight_bit)
      end

      it 'reports a truncated 16-bit binary PGM raster and restores the input position' do
        source = StringIO.new("P5\n1 1\n1023\n\0".b)
        source.pos = 3

        expect { TerminalImage.encode(source, **options) }
          .to raise_error(TerminalImage::ConversionError, 'Truncated 16-bit PGM raster')
        expect(source.pos).to eq(3)
      end

      it 'preserves the red and green regions of 8-bit and 16-bit binary PPM images' do
        preview = lambda do |maximum, format, separator|
          row = ([maximum, 0, 0] * 16) + ([0, maximum, 0] * 16)
          raster = (row * 32).pack(format)
          header = "P6\n32 32\n#{maximum}#{separator}"
          TerminalImage.encode(StringIO.new(header.b + raster), **options)
        end

        eight_bit = preview.call(255, 'C*', "\n")
        expect(eight_bit).to match(/#\d+;2;(?:9\d|100);0;0(?:\D|\z)/)
        expect(eight_bit).to match(/#\d+;2;0;(?:9\d|100);0(?:\D|\z)/)
        expect(preview.call(65_535, 'n*', "\n")).to eq(eight_bit)
        expect(preview.call(1023, 'n*', "# maximum\n")).to eq(eight_bit)
      end

      it 'encodes a PNG within the source raster limit' do
        output = File.open('spec/files/sample.png', 'rb') { |png| TerminalImage.encode(png, **options) }

        expect(output).to match(/\A\eP[^\e]+\e\\\n?\z/)
      end

      it 'encodes a single frame from an infinitely looping GIF' do
        output = Timeout.timeout(5) do
          File.open(gif_path, 'rb') { |gif| TerminalImage.encode(gif, **options) }
        end

        expect(output).to match(/\A\eP[^\e]+\e\\\n?\z/)
      end

      it 'shows a single frame from an infinitely looping GIF' do
        expect do
          Timeout.timeout(5) do
            File.open(gif_path, 'rb') { |gif| TerminalImage.show(gif, **options) }
          end
        end.to output(/\A\eP[^\e]+\e\\\n\z/).to_stdout
      end
    end
  end
end
