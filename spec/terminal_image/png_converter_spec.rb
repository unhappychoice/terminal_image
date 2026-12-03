# frozen_string_literal: true

require 'terminal_image'

RSpec.describe TerminalImage::PngConverter do
  let(:image_magick) { TerminalImage.send(:image_magick_command) }
  let(:command) { image_magick.first }
  let(:executable) { image_magick.last }

  describe 'conversion with ImageMagick' do
    before { skip 'ImageMagick is not installed' unless image_magick }

    def image_input(*args)
      bytes, error, status = Open3.capture3(executable, *args, binmode: true)
      raise error unless status.success?

      StringIO.new(bytes)
    end

    it 'keeps the dimensions of a GIF narrower than the terminal' do
      File.open('spec/files/sample.gif', 'rb') do |file|
        png = described_class.convert(file, type: :gif, command: command, executable: executable, width: 200)

        expect(FastImage.type(png)).to eq(:png)
        expect(FastImage.size(png)).to eq([150, 150])
      end
    end

    it 'samples the first frame without blending its colors or transparency' do
      gif = image_input('-size', '8x6', 'xc:none', '-fill', 'red', '-draw', 'rectangle 0,0 3,5', 'xc:blue', 'gif:-')
      png = described_class.convert(gif, type: :gif, command: command, executable: executable, width: 4)
      image = ChunkyPNG::Image.from_io(png)

      expect([image.width, image.height]).to eq([4, 3])
      red = ChunkyPNG::Color.rgb(255, 0, 0)
      expect(image.pixels.each_slice(4).map { |row| row.first(2) }).to eq([[red, red]] * 3)
      transparent = image.pixels.each_slice(4).flat_map { |row| row.last(2) }
      expect(transparent.map { |color| ChunkyPNG::Color.a(color) }).to eq([0] * 6)
    end

    it 'loads the bundled restrictions on delegates and indirect reads' do
      env = { 'MAGICK_CONFIGURE_PATH' => described_class::POLICY_DIRECTORY }
      policies, status = Open3.capture2e(env, executable, '-list', 'policy')
      bundled_policy = policies.split(/^Path: /).find do |section|
        section.start_with?(File.join(described_class::POLICY_DIRECTORY, 'policy.xml'))
      end

      expect(status).to be_success
      expect(bundled_policy).to match(/Policy: Delegate\s+rights: None\s+pattern: \*/)
      expect(bundled_policy).to match(/Policy: Path\s+rights: None\s+pattern: @\*/)
    end

    { jpg: 'jpeg', gif: 'gif', webp: 'webp' }.each do |extension, decoder|
      it "renders a #{decoder.upcase} fixture through the ANSI fallback with the conversion policy" do
        allow(ENV).to receive(:fetch).with('TERM_PROGRAM', nil).and_return(nil)
        allow(TerminalImage).to receive(:which).with('img2sixel').and_return(nil)
        allow(TerminalImage).to receive(:image_magick_command).and_return(image_magick)
        allow(TerminalImage::AnsiEncoder).to receive(:terminal_width).and_return(4)
        expect(Open3).to receive(:popen2)
          .with({ 'MAGICK_CONFIGURE_PATH' => described_class::POLICY_DIRECTORY }, executable,
                *described_class::RESOURCE_LIMITS, "#{decoder}:-[0]", '-sample', '4x>', 'png:-', err: File::NULL)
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
      allow(TerminalImage).to receive(:which).with('img2sixel').and_return(nil)
      allow(TerminalImage).to receive(:image_magick_command).and_return(image_magick)
      allow(TerminalImage::AnsiEncoder).to receive(:terminal_width).and_return(80)
      expect(ChunkyPNG::Image).to receive(:from_datastream).and_wrap_original do |decode, stream|
        header = stream.header_chunk
        expect([header.width, header.height]).to eq([80, 80])
        decode.call(stream)
      end

      TerminalImage.encode(jpeg)
    end
  end

  describe '.validated_image_magick?' do
    it 'rejects an executable that disappears before its identity is checked' do
      Dir.mktmpdir do |directory|
        path = File.join(directory, 'magick')

        expect(Open3).not_to receive(:capture2e)
        expect(described_class.validated_image_magick?('magick', path)).to be(false)
      end
    end
  end

  describe '.image_magick?' do
    it 'accepts a command that reports ImageMagick' do
      allow(Open3).to receive(:capture2e) { ["Version: ImageMagick 7.1.1\n", instance_double(Process::Status, success?: true)] }
      expect(described_class.image_magick?('convert')).to be(true)
    end

    it 'rejects another program with the same name' do
      allow(Open3).to receive(:capture2e) { ['Invalid drive specification', instance_double(Process::Status, success?: false)] }
      expect(described_class.image_magick?('convert')).to be(false)
    end

    it 'rejects a command that cannot be run' do
      allow(Open3).to receive(:capture2e).and_raise(Errno::ENOENT)
      expect(described_class.image_magick?('convert')).to be(false)
    end
  end
end
