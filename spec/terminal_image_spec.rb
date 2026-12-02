# frozen_string_literal: true

require 'terminal_image'

RSpec.describe TerminalImage do # rubocop:disable Metrics/BlockLength
  it 'has a version number' do
    expect(TerminalImage::VERSION).not_to be nil
  end

  before do
    allow(ENV).to receive(:[]).and_call_original
    %w[TERM TMUX STY].each { |key| allow(ENV).to receive(:[]).with(key).and_return(nil) }
  end

  shared_context 'with direct Kitty' do
    let(:png_path) { 'spec/files/sample.png' }
    let(:kitty_encoding) { File.open(png_path, 'rb') { |image| TerminalImage::KittyEncoder.encode(image) } }

    before do
      allow(ENV).to receive(:fetch).and_call_original
      allow(ENV).to receive(:fetch).with('TERM_PROGRAM', nil).and_return(nil)
      allow(ENV).to receive(:[]).with('TERM').and_return('xterm-kitty')
    end
  end

  shared_context 'with an image URL' do
    let(:url) { 'http://example.com/sample.png' }
    let(:source) { URI.parse(url) }

    around do |example|
      Dir.mktmpdir do |directory|
        @download_directory = directory
        example.run
      end
    end

    before do
      allow(URI).to receive(:parse).with(url).and_return(source)
      allow(source).to receive(:open) do |&block|
        File.open('spec/files/sample.png', 'rb') do |response|
          expect(response).not_to receive(:read).with(no_args)
          block.call(response)
        end
      end
      allow(Tempfile).to receive(:create).and_wrap_original do |create, &block|
        create.call('image', @download_directory, &block)
      end
    end

    after do
      expect(Dir.children(@download_directory)).to be_empty
    end
  end

  shared_examples 'a URL renderer that cleans up on failure' do |method|
    it 'rejects a malformed URL' do
      malformed_url = 'https://example.com/invalid path.png'
      allow(URI).to receive(:parse).with(malformed_url).and_call_original
      expect { TerminalImage.public_send(method, malformed_url) }.to raise_error(URI::InvalidURIError)
    end

    it 'removes the temporary file when the download fails' do
      allow(source).to receive(:open).and_raise(IOError, 'download failed')
      expect { TerminalImage.public_send(method, url) }.to raise_error(IOError, 'download failed')
    end

    it 'removes the temporary file when rendering fails' do
      allow(TerminalImage).to receive(:render).and_raise(ArgumentError, 'rendering failed')
      expect { TerminalImage.public_send(method, url) }.to raise_error(ArgumentError, 'rendering failed')
    end
  end

  describe '#show_url' do
    include_context 'with an image URL'
    include_examples 'a URL renderer that cleans up on failure', :show_url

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
      it 'matches the encoded URL printed with puts' do
        encoding = TerminalImage.encode_url(url)
        expect(encoding).not_to be_empty
        expected = StringIO.new.tap { |stream| stream.puts(encoding) }.string
        expect { TerminalImage.show_url(url) }.to output(expected).to_stdout
      end
    end
  end

  describe '#show' do
    let(:file) { File.open('spec/files/sample.png') }

    context 'with Kitty' do
      include_context 'with direct Kitty'
      it { expect { TerminalImage.show(file) }.to output("#{kitty_encoding}\n").to_stdout }

      [6144, 6145].each do |size|
        it "streams #{size} bytes with the same output as encode" do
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
    end

    context 'with sixel' do
      let(:expected) { "\eP#{File.read('spec/files/sample_encoded_sixel')}\e\\\n" }
      before { allow(ENV).to receive(:fetch) { 'Not a iTerm' } }
      it { expect { TerminalImage.show(file) }.to output(expected).to_stdout }

      it 'writes the first chunk before the converter exits and bounds each write' do
        Dir.mktmpdir do |directory|
          signal = File.join(directory, 'continue')
          converter = File.join(directory, 'test converter')
          File.write(converter, <<~RUBY)
            #!#{RbConfig.ruby}
            require 'timeout'
            STDOUT.sync = true
            STDOUT.write('first')
            Timeout.timeout(5) { sleep(0.01) until File.exist?(#{signal.inspect}) }
            STDOUT.write('x' * 100_000)
          RUBY
          File.chmod(0o755, converter)
          allow(TerminalImage).to receive(:which).with('img2sixel').and_return(converter)

          expect do
            allow($stdout).to receive(:write).and_wrap_original do |write, chunk|
              expect(chunk.bytesize).to be <= 16 * 1024
              result = write.call(chunk)
              File.write(signal, '') if chunk == 'first'
              result
            end
            TerminalImage.show(file)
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
          allow(TerminalImage).to receive(:which).with('img2sixel').and_return(converter)
          yield
        end
      end
    end
  end

  describe '#encode_url' do
    include_context 'with an image URL'
    include_examples 'a URL renderer that cleans up on failure', :encode_url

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
        expect(TerminalImage.encode_url(url)).to eq(local_encoding)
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

    it 'raises a conversion error from encode' do
      expect { TerminalImage.encode(@invalid_image) }
        .to raise_error(TerminalImage::ConversionError, /img2sixel could not convert the image.*exit \d+/)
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
          allow(TerminalImage).to receive(:which).with('img2sixel').and_return(converter)

          expect do
            expect { TerminalImage.public_send(method, @invalid_image) }.to raise_error(
              TerminalImage::ConversionError, /img2sixel could not convert the image.*exit 0.*: no Sixel data produced/
            )
          end.not_to output.to_stdout
        end
      end
    end

    it 'reports diagnostics after streaming partial output' do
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
        allow(TerminalImage).to receive(:which).with('img2sixel').and_return(converter)

        expect do
          expect { TerminalImage.show(@invalid_image) }.to raise_error(
            TerminalImage::ConversionError, /img2sixel could not convert the image.*exit 7.*: diagnostic/
          )
        end.to output('partial').to_stdout
      end
    end
  end

  describe '#encode' do # rubocop:disable Metrics/BlockLength
    let(:file) { File.open('spec/files/sample.png') }

    context 'with Kitty' do
      include_context 'with direct Kitty'

      it 'selects Kitty for PNG before Sixel' do
        expect(TerminalImage).not_to receive(:which)
        expect(TerminalImage.encode(file)).to eq(kitty_encoding)
      end

      it 'keeps Sixel available for non-PNG files' do
        File.open('spec/files/sample.gif', 'rb') do |gif|
          expect(TerminalImage).to receive(:render_sixel).with(gif, anything, nil).and_return('sixel output')
          expect(TerminalImage.encode(gif)).to eq('sixel output')
        end
      end

      %w[TMUX STY].each do |key|
        it "keeps Sixel available when #{key} identifies a multiplexer" do
          allow(ENV).to receive(:[]).with(key).and_return('session')
          expect(TerminalImage.encode(file)).to start_with("\eP")
        end
      end

      it 'falls back to ANSI for ambiguous terminals without Sixel' do
        allow(ENV).to receive(:[]).with('TERM').and_return('screen-256color')
        allow(TerminalImage).to receive(:which).with('img2sixel').and_return(nil)
        expect(TerminalImage.encode(file)).to eq(TerminalImage::AnsiEncoder.encode(file))
      end
    end

    context 'with iTerm2' do
      let(:expected) { "\e]1337;#{File.read('spec/files/sample_encoded_iterm')}\a" }
      before { allow(ENV).to receive(:fetch) { 'iTerm.app' } }
      it { expect(TerminalImage.encode(file)).to eq(expected) }

      it 'raises when the image dimensions cannot be determined' do
        File.open(__FILE__, 'rb') do |invalid_image|
          expect { TerminalImage.encode(invalid_image) }
            .to raise_error(TerminalImage::UnsupportedFormat, 'Could not determine image dimensions')
        end
      end
    end

    context 'with sixel' do
      let(:expected) { "\eP#{File.read('spec/files/sample_encoded_sixel')}\e\\" }
      before { allow(ENV).to receive(:fetch) { 'Not a iTerm' } }
      it { expect(TerminalImage.encode(file)).to eq(expected) }
    end

    context 'without iTerm2 and libsixel' do
      before { allow(ENV).to receive(:fetch) { 'Not a iTerm' } }
      before { allow(TerminalImage).to receive(:which) { false } }
      before { allow(TerminalImage::AnsiEncoder).to receive(:terminal_width) { 30 } }

      it 'falls back to ANSI colors' do
        expect(TerminalImage.encode(file)).to eq(TerminalImage::AnsiEncoder.encode(File.open(file.path), width: 30))
      end

      it 'reports an incomplete PNG chunk in the ANSI fallback' do
        png = ChunkyPNG::Image.new(1, 1).to_blob
        truncated = StringIO.new(png.byteslice(0, png.bytesize - 1))

        expect { TerminalImage.encode(truncated) }
          .to raise_error(ChunkyPNG::ExpectationFailed, "Couldn't read 4 bytes from PNG chunk IEND.")
      end

      it 'raises for other formats when ImageMagick is not installed' do
        expect { TerminalImage.encode(File.open('spec/files/sample.gif')) }
          .to raise_error(TerminalImage::UnsupportedFormat, /Install ImageMagick to show gif images/)
      end

      it 'keeps UnsupportedFormat rescuable as UnsupportedTerminal' do
        expect(TerminalImage::UnsupportedFormat.ancestors).to include(TerminalImage::UnsupportedTerminal)
      end
    end

    context 'when the ANSI fallback cannot read the console size' do
      before do
        allow(ENV).to receive(:fetch).with('TERM_PROGRAM', nil).and_return(nil)
        allow(ENV).to receive(:fetch).with('COLUMNS', nil).and_return('1')
        allow(TerminalImage).to receive(:which).with('img2sixel').and_return(nil)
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
      before { allow(TerminalImage::PngConverter).to receive(:pipe) { [png, status] } }

      def stub_command(path, version: 'Version: ImageMagick')
        File.write(path, version)
        File.chmod(0o755, path)
        probe_status = instance_double(Process::Status, success?: true)
        allow(Open3).to receive(:capture2e).with(path, '-version').and_return([version, probe_status])
      end

      it 'encodes PNG as ANSI without probing or invoking ImageMagick' do
        stub_command(magick)
        allow(TerminalImage::PngConverter).to receive(:convert).and_return(StringIO.new(png))

        expect(TerminalImage.encode(file)).to eq(TerminalImage::AnsiEncoder.encode(File.open(file.path), width: 30))
        expect(Open3).not_to have_received(:capture2e)
        expect(TerminalImage::PngConverter).not_to have_received(:convert)
      end

      it 'probes magick once and converts the first frame on every render' do
        stub_command(magick)
        stub_command(convert)
        expected = TerminalImage::AnsiEncoder.encode(File.open(file.path), width: 30)
        2.times { expect(TerminalImage.encode(gif)).to eq(expected) }

        expect(Open3).to have_received(:capture2e).with(magick, '-version').once
        expect(Open3).not_to have_received(:capture2e).with(convert, '-version')
        expect(TerminalImage::PngConverter).to have_received(:pipe)
          .with([magick, *TerminalImage::PngConverter::RESOURCE_LIMITS, '-[0]', '-sample', '30x>', 'png:-'], gif).twice
      end

      it 'retries a failed magick probe and caches the successful retry' do
        stub_command(magick)
        failed_status = instance_double(Process::Status, success?: false)
        allow(Open3).to receive(:capture2e).with(magick, '-version')
          .and_return(['Temporary failure', failed_status], ['Version: ImageMagick', status])

        expect { TerminalImage.encode(gif) }
          .to raise_error(TerminalImage::UnsupportedFormat, /Install ImageMagick/)
        expected = TerminalImage::AnsiEncoder.encode(File.open(file.path), width: 30)
        2.times { expect(TerminalImage.encode(gif)).to eq(expected) }

        expect(Open3).to have_received(:capture2e).with(magick, '-version').twice
        expect(TerminalImage::PngConverter).to have_received(:pipe).twice
      end

      it 'validates the executable discovered after PATH changes' do
        stub_command(magick)
        TerminalImage.encode(gif)

        Dir.mktmpdir do |directory|
          new_magick = File.join(directory, 'magick')
          stub_command(new_magick)
          allow(ENV).to receive(:[]).with('PATH').and_return(directory)
          TerminalImage.encode(gif)

          expect(Open3).to have_received(:capture2e).with(new_magick, '-version').once
          expect(TerminalImage::PngConverter).to have_received(:pipe)
            .with([new_magick, *TerminalImage::PngConverter::RESOURCE_LIMITS, '-[0]', '-sample', '30x>', 'png:-'], gif)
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

        expect(Open3).to have_received(:capture2e).with(executable, '-version').once
        expect(TerminalImage::PngConverter).to have_received(:pipe)
          .with([executable, *TerminalImage::PngConverter::RESOURCE_LIMITS, '-[0]', '-sample', '30x>', 'png:-'], gif)
      end

      it 'revalidates convert when its contents change at the same path' do
        stub_command(convert)
        TerminalImage.encode(gif)

        stub_command(convert, version: 'Another conversion tool')
        2.times do
          expect { TerminalImage.encode(gif) }
            .to raise_error(TerminalImage::UnsupportedFormat, /Install ImageMagick/)
        end
        expect(Open3).to have_received(:capture2e).with(convert, '-version').exactly(3).times
        expect(TerminalImage::PngConverter).to have_received(:pipe).once
      end

      it 'falls back to convert without magick' do
        stub_command(convert)
        TerminalImage.encode(gif)
        expect(TerminalImage::PngConverter).to have_received(:pipe)
          .with([convert, *TerminalImage::PngConverter::RESOURCE_LIMITS, '-[0]', '-sample', '30x>', 'png:-'], gif)
      end

      it 'rejects oversized images before converting them' do
        stub_command(magick)
        allow(FastImage).to receive(:size) { [10_000, 10_000] }
        expect { TerminalImage.encode(gif) }.to raise_error(TerminalImage::ImageTooLarge)
        expect(TerminalImage::PngConverter).not_to have_received(:pipe)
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
