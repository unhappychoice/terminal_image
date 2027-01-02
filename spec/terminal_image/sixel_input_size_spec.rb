# frozen_string_literal: true

require 'stringio'

RSpec.describe TerminalImage::SixelInputSize do
  describe '.probe' do
    it 'uses the GIF canvas before attempting the signatureless TGA probe' do
      source = StringIO.new('GIF89a' + [17, 11].pack('v2'))
      expect(FastImage).not_to receive(:type)
      expect(described_class).not_to receive(:tga_dimensions)

      expect(described_class.probe(source).dimensions).to eq([17, 11])
    end

    it 'uses the cached JPEG type and stored dimensions before trying TGA' do
      source = StringIO.new(File.binread('spec/files/orientation-6.jpg'))
      source.pos = 4
      preview = double(type: :jpeg)
      expect(FastImage).not_to receive(:type)
      expect(described_class).not_to receive(:tga_dimensions)

      expect(described_class.probe(source, preview: preview).dimensions).to eq([3, 1])
      expect(source.pos).to eq(4)
    end

    it 'leaves unknown dimensions unset without requested bounds' do
      expect(FastImage).not_to receive(:size)

      expect(described_class.probe(StringIO.new('unknown'))).to have_attributes(dimensions: nil, header: nil)
    end

    it 'rejects unknown dimensions and restores the position when bounds require sizing' do
      source = StringIO.new('unknown')
      source.pos = 3
      expect(FastImage).to receive(:size).with(have_attributes(pos: 0)).once.and_call_original

      expect { described_class.probe(source, require_dimensions: true) }
        .to raise_error(TerminalImage::UnsupportedFormat, 'Could not determine image dimensions')
      expect(source.pos).to eq(3)
    end
  end

  describe '.hdr_dimensions' do
    it 'reads width and height in raster order from an RGBE header' do
      source = StringIO.new("#?RGBE\nFORMAT=32-bit_rle_rgbe\n\n-Y 8 +X 17\n")

      expect(described_class.hdr_dimensions(source)).to eq([17, 8])
    end

    it 'skips a comment spanning multiple reads without treating its final newline as a separator' do
      source = StringIO.new("#?RADIANCE\n#{'#' * 32_768}\nFORMAT=32-bit_rle_rgbe\n\n-Y 2 +X 3\n")

      expect(described_class.probe(source).dimensions).to eq([3, 2])
    end

    it 'rejects unterminated metadata in bounded reads before unsized conversion' do
      source = StringIO.new("#?RADIANCE\nFORMAT=32-bit_rle_rgbe\n" + ('x' * 32_768))
      source.pos = 3
      expect(source).to receive(:gets).with("\n", 16 * 1024).at_least(3).times.and_call_original
      expect(Process).not_to receive(:spawn)

      expect { TerminalImage::SixelEncoder.render(source, 'img2sixel', nil) }
        .to raise_error(TerminalImage::UnsupportedFormat, 'Could not determine image dimensions')
      expect(source.pos).to eq(3)
    end

    it 'includes metadata reads in the conversion deadline' do
      source = StringIO.new("#?RADIANCE\n" + ('x' * 32_768))
      stub_const('TerminalImage::SixelEncoder::CONVERSION_TIMEOUT', 0.1)
      allow(source).to receive(:gets) { sleep 1 }
      expect(Process).not_to receive(:spawn)

      expect { TerminalImage::SixelEncoder.render(source, 'img2sixel', nil) }
        .to raise_error(TerminalImage::ConversionError, /timed out/)
    end

    ["\n-Y 8 +X 8\n", "FORMAT=32-bit_rle_rgbe\n-Y 8 +X 8\n",
     "FORMAT=32-bit_rle_rgbe\n\n-Y 0 +X 8\n", "FORMAT=32-bit_rle_rgbe\n\n-Y 8 +X 8"].each do |header|
      it "rejects incomplete or invalid metadata #{header.inspect}" do
        expect(described_class.hdr_dimensions(StringIO.new("#?RADIANCE\n#{header}"))).to be_nil
      end
    end
  end

  describe '.read' do
    { '0' => :plain, ' ' => :spaced }.each do |last, format|
      it "measures the raster and records a long #{format} header" do
        source = StringIO.new("\eP#{'0' * (64 * 1024)}#{last}q~")

        expect(described_class.read(source)).to have_attributes(
          dimensions: [1, 6], header_size: source.size - 1, spaced: format == :spaced
        )
      end
    end

    it 'reads long parameters in bounded blocks and measures the buffered raster' do
      parameters = " 1;" + ('0' * (64 * 1024))
      source = StringIO.new("\x90#{parameters}q!17~\e\\".b)
      expect(source).not_to receive(:getbyte)
      expect(source).to receive(:read).with(2).once.and_call_original
      expect(source).to receive(:read).with(1).once.and_call_original
      expect(source).to receive(:read).with(16 * 1024, anything).exactly(5).times.and_call_original

      expect(described_class.read(source)).to have_attributes(
        dimensions: [17, 6], header_size: parameters.bytesize + 2, spaced: true
      )
    end

    [16_383, 16_384].each do |length|
      it "recognizes the command after #{length} parameter bytes" do
        parameters = "1;\t\n\v\f\r".ljust(length, '0')
        source = StringIO.new("\eP#{parameters}q !12~\e\\")

        expect(described_class.read(source)).to have_attributes(
          dimensions: [12, 6], header_size: length + 3, spaced: false
        )
      end
    end

    it 'rejects a header ending without a command' do
      expect(described_class.read(StringIO.new("\eP" + ('0' * 16_384)))).to be_nil
    end

    it 'ignores spaced parameters followed by a different command' do
      expect(described_class.read(StringIO.new("\eP0 pq~"))).to be_nil
    end

    it 'stops reading after the raster terminator' do
      source = StringIO.new("\ePq~\e\\" + (' ' * (1024 * 1024)))

      expect(described_class.read(source).dimensions).to eq([1, 6])
      expect(source.pos).to be <= 3 + (16 * 1024)
    end

    it 'allows oversized attributes to be replaced after a block of blank columns' do
      source = StringIO.new("\ePq\"1;1;9000;6000~#{'?' * (16 * 1024)}$\"1;1;17;11~\e\\")

      expect(described_class.read(source).dimensions).to eq([17, 11])
    end

    {
      'raster attribute width' => ['"1;1;1', '7;11$' + "~\e\\", [17, 11]],
      'raster attribute height' => ['"1;1;17;1', "1~\e\\", [17, 11]],
      'palette parameters' => ['#1;2;1', "00;0;0!12~\e\\", [12, 6]],
      'repeat count' => ['!1', "2~\e\\", [12, 6]],
      'resumed DCS introducer' => ["!8~\e", "P0;0q!9~-^\e\\", [17, 11]],
      'resumed DCS parameters' => ["!8~\eP0;", "0q!9~-^\e\\", [17, 11]],
      'terminator' => ["~\e", '\\!100~', [1, 6]],
      'attributes discarded at ESC' => ['~"1;1;17;11', "\e\\", [1, 6]]
    }.each do |boundary, (first, second, dimensions)|
      it "preserves dimensions with #{boundary} split across blocks" do
        padding = ' ' * ((16 * 1024) - 1 - first.bytesize)
        source = StringIO.new("\ePq#{padding}#{first}#{second}")

        expect(described_class.read(source).dimensions).to eq(dimensions)
        expect(source.pos).to eq(source.size)
      end
    end

    it 'skips oversized palette and unused attribute fields' do
      digits = '9' * (64 * 1024)
      source = StringIO.new("\x90q\"#{digits};#{digits};17;11;#{digits}##{digits}!12~\x9c".b)

      expect(described_class.read(source).dimensions).to eq([17, 11])
    end

    it 'bounds significant numeric parameters even when they span several blocks' do
      digits = '9' * (64 * 1024)
      source = StringIO.new("\ePq!#{digits}~\e\\")

      expect { described_class.read(source) }
        .to raise_error(TerminalImage::ImageTooLarge, /#{(2**63) - 1}x6 exceeds/)
    end

    it 'discards pending attributes at end of input' do
      source = StringIO.new("\ePq~\"1;1;17;11")

      expect(described_class.read(source).dimensions).to eq([1, 6])
    end
  end
end
