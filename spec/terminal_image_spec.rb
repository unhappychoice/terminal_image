# frozen_string_literal: true

require 'terminal_image'

RSpec.describe TerminalImage do # rubocop:disable Metrics/BlockLength
  it 'has a version number' do
    expect(TerminalImage::VERSION).not_to be nil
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

  shared_context 'with ANSI fallback' do
    let(:ansi_encoder) { TerminalImage::AnsiEncoder }

    before do
      allow(ENV).to receive(:fetch).with('TERM_PROGRAM', nil).and_return(nil)
      allow(TerminalImage).to receive(:which).with('img2sixel').and_return(nil)
      allow(ansi_encoder).to receive(:terminal_width).and_return(2)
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
      allow(ENV).to receive(:fetch).with('TERM_PROGRAM', nil).and_return('iTerm.app')
      allow(FastImage).to receive(:size).and_raise(ArgumentError, 'rendering failed')
      expect { TerminalImage.public_send(method, url) }.to raise_error(ArgumentError, 'rendering failed')
    end
  end

  describe '#show_url' do
    include_context 'with an image URL'
    include_examples 'a URL renderer that cleans up on failure', :show_url

    context 'with ANSI fallback' do
      include_context 'with ANSI fallback'

      it 'prints the complete URL encoding with a final newline' do
        encoding = File.open('spec/files/sample.png', 'rb') { |image| ansi_encoder.encode(image) }
        expect(TerminalImage.encode_url(url)).to eq(encoding)
        expect { TerminalImage.show_url(url) }.to output("#{encoding}\n").to_stdout
      end
    end

    context 'with iTerm2' do
      let(:expected) { "\e]1337;#{File.read('spec/files/sample_encoded_iterm')}\a\n" }
      before { allow(ENV).to receive(:fetch) { 'iTerm.app' } }
      it { expect { TerminalImage.show_url(url) }.to output(expected).to_stdout }
    end

    context 'with sixel' do
      before do
        allow(ENV).to receive(:fetch) { 'Not a iTerm' }
        allow(TerminalImage).to receive(:which) { true }
      end
      it 'matches sixel output from the local image' do
        local_encoding = File.open('spec/files/sample.png', 'rb') { |file| TerminalImage.encode(file) }
        expect(local_encoding).not_to be_empty
        expect { TerminalImage.show_url(url) }.to output("#{local_encoding}\n").to_stdout
      end
    end
  end

  describe '#show' do
    let(:file) { File.open('spec/files/sample.png') }

    context 'with ANSI fallback' do
      include_context 'with ANSI fallback'

      it 'writes each row before encoding the next row' do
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

        expect { TerminalImage.show(StringIO.new(image.to_blob)) }.to output("#{encoding}\n").to_stdout
      end
    end

    context 'with iTerm2' do
      let(:expected) { "\e]1337;#{File.read('spec/files/sample_encoded_iterm')}\a\n" }
      before { allow(ENV).to receive(:fetch) { 'iTerm.app' } }
      it { expect { TerminalImage.show(file) }.to output(expected).to_stdout }
    end

    context 'with sixel' do
      let(:expected) { "\eP#{File.read('spec/files/sample_encoded_sixel')}\e\\\n" }
      before do
        allow(ENV).to receive(:fetch) { 'Not a iTerm' }
        allow(TerminalImage).to receive(:which) { true }
      end
      it { expect { TerminalImage.show(file) }.to output(expected).to_stdout }
    end
  end

  describe '#encode_url' do
    include_context 'with an image URL'
    include_examples 'a URL renderer that cleans up on failure', :encode_url

    context 'with iTerm2' do
      let(:expected) { "\e]1337;#{File.read('spec/files/sample_encoded_iterm')}\a" }
      before { allow(ENV).to receive(:fetch) { 'iTerm.app' } }
      it { expect(TerminalImage.encode_url(url)).to eq(expected) }
    end

    context 'with sixel' do
      before { allow(ENV).to receive(:fetch) { 'Not a iTerm' } }
      before { allow(TerminalImage).to receive(:which) { true } }
      it 'matches sixel output from the local image' do
        local_encoding = File.open('spec/files/sample.png', 'rb') { |file| TerminalImage.encode(file) }
        expect(local_encoding).not_to be_empty
        expect(TerminalImage.encode_url(url)).to eq(local_encoding)
      end
    end
  end

  describe '#encode' do # rubocop:disable Metrics/BlockLength
    let(:file) { File.open('spec/files/sample.png') }

    context 'with iTerm2' do
      let(:expected) { "\e]1337;#{File.read('spec/files/sample_encoded_iterm')}\a" }
      before { allow(ENV).to receive(:fetch) { 'iTerm.app' } }
      it { expect(TerminalImage.encode(file)).to eq(expected) }
    end

    context 'with sixel' do
      let(:expected) { "\eP#{File.read('spec/files/sample_encoded_sixel')}\e\\" }
      before { allow(ENV).to receive(:fetch) { 'Not a iTerm' } }
      before { allow(TerminalImage).to receive(:which) { true } }
      it { expect(TerminalImage.encode(file)).to eq(expected) }
    end

    context 'without iTerm2 and libsixel' do
      before { allow(ENV).to receive(:fetch) { 'Not a iTerm' } }
      before { allow(TerminalImage).to receive(:which) { false } }
      before { allow(TerminalImage::AnsiEncoder).to receive(:terminal_width) { 30 } }

      it 'falls back to ANSI colors' do
        expect(TerminalImage.encode(file)).to eq(TerminalImage::AnsiEncoder.encode(File.open(file.path), width: 30))
      end

      it 'raises for other formats when ImageMagick is not installed' do
        expect { TerminalImage.encode(File.open('spec/files/sample.gif')) }
          .to raise_error(TerminalImage::UnsupportedFormat, /Install ImageMagick to show gif images/)
      end

      it 'keeps UnsupportedFormat rescuable as UnsupportedTerminal' do
        expect(TerminalImage::UnsupportedFormat.ancestors).to include(TerminalImage::UnsupportedTerminal)
      end
    end

    context 'without iTerm2 and libsixel but with ImageMagick' do # rubocop:disable Metrics/BlockLength
      let(:gif) { File.open('spec/files/sample.gif') }
      let(:status) { instance_double(Process::Status, success?: true) }
      let(:png) { File.binread('spec/files/sample.png') }

      before { allow(ENV).to receive(:fetch) { 'Not a iTerm' } }
      before { allow(TerminalImage::AnsiEncoder).to receive(:terminal_width) { 30 } }
      before { allow(TerminalImage::PngConverter).to receive(:pipe) { [png, status] } }

      def stub_commands(*available, image_magick: available)
        allow(TerminalImage).to receive(:which) { |cmd| available.include?(cmd) ? "/usr/bin/#{cmd}" : nil }
        allow(TerminalImage::PngConverter).to receive(:image_magick?) { |cmd| image_magick.include?(cmd) }
      end

      it 'encodes PNG as ANSI without probing or invoking ImageMagick' do
        stub_commands('magick')
        allow(TerminalImage::PngConverter).to receive(:convert).and_return(StringIO.new(png))

        expect(TerminalImage.encode(file)).to eq(TerminalImage::AnsiEncoder.encode(File.open(file.path), width: 30))
        expect(TerminalImage::PngConverter).not_to have_received(:image_magick?)
        expect(TerminalImage::PngConverter).not_to have_received(:convert)
      end

      it 'converts the first frame to PNG with magick' do
        stub_commands('magick', 'convert')
        expect(TerminalImage.encode(gif)).to eq(TerminalImage::AnsiEncoder.encode(File.open(file.path), width: 30))
        expect(TerminalImage::PngConverter).to have_received(:pipe)
          .with(['magick', *TerminalImage::PngConverter::RESOURCE_LIMITS, '-[0]', 'png:-'], gif)
      end

      it 'falls back to convert without magick' do
        stub_commands('convert')
        TerminalImage.encode(gif)
        expect(TerminalImage::PngConverter).to have_received(:pipe).with(['convert', *TerminalImage::PngConverter::RESOURCE_LIMITS, '-[0]', 'png:-'], gif)
      end

      it 'ignores a convert command that is not ImageMagick' do
        stub_commands('convert', image_magick: [])
        expect { TerminalImage.encode(gif) }.to raise_error(TerminalImage::UnsupportedFormat, /Install ImageMagick/)
        expect(TerminalImage::PngConverter).not_to have_received(:pipe)
      end

      it 'rejects oversized images before converting them' do
        stub_commands('magick')
        allow(FastImage).to receive(:size) { [10_000, 10_000] }
        expect { TerminalImage.encode(gif) }.to raise_error(TerminalImage::ImageTooLarge)
        expect(TerminalImage::PngConverter).not_to have_received(:pipe)
      end

      it 'raises when the conversion fails' do
        stub_commands('convert')
        allow(status).to receive(:success?) { false }
        expect { TerminalImage.encode(gif) }
          .to raise_error(TerminalImage::UnsupportedFormat, /convert could not convert the image/)
      end
    end
  end
end
