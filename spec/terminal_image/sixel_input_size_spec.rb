# frozen_string_literal: true

require 'stringio'

RSpec.describe TerminalImage::SixelInputSize do
  describe '.hdr_dimensions' do
    def dimensions(source)
      described_class.hdr_dimensions(source, source.read(24))
    end

    it 'reads width and height in raster order from an RGBE header' do
      source = StringIO.new("#?RGBE\nFORMAT=32-bit_rle_rgbe\n\n-Y 8 +X 17\n")

      expect(dimensions(source)).to eq([17, 8])
    end

    it 'limits the header probe even if the metadata never ends' do
      source = StringIO.new("#?RADIANCE\nFORMAT=32-bit_rle_rgbe\n" + ('x' * 32_768))

      expect(dimensions(source)).to be_nil
      expect(source.pos).to be <= 16 * 1024
    end

    ["\n-Y 8 +X 8\n", "FORMAT=32-bit_rle_rgbe\n-Y 8 +X 8\n",
     "FORMAT=32-bit_rle_rgbe\n\n-Y 0 +X 8\n", "FORMAT=32-bit_rle_rgbe\n\n-Y 8 +X 8"].each do |header|
      it "rejects incomplete or invalid metadata #{header.inspect}" do
        expect(dimensions(StringIO.new("#?RADIANCE\n#{header}"))).to be_nil
      end
    end
  end

  describe '.sixel_header' do
    { '0' => :plain, ' ' => :spaced }.each do |last, format|
      it "returns only the format of a long #{format} header" do
        source = StringIO.new("\eP#{'0' * (64 * 1024)}#{last}q~")

        expect(described_class.sixel_header(source)).to eq(format)
        expect(source.getbyte).to eq('~'.ord)
      end
    end

    it 'ignores spaced parameters followed by a different command' do
      expect(described_class.sixel_header(StringIO.new("\eP0 p"))).to be_nil
    end
  end

  describe '.sixel_dimensions' do
    it 'stops reading after the raster terminator' do
      source = StringIO.new("\ePq~\e\\" + (' ' * (1024 * 1024)))

      expect(described_class.sixel_dimensions(source)).to eq([1, 6])
      expect(source.pos).to be <= 3 + (16 * 1024)
    end

    it 'allows oversized attributes to be replaced after a block of blank columns' do
      source = StringIO.new("\ePq\"1;1;9000;6000~#{'?' * (16 * 1024)}$\"1;1;17;11~\e\\")

      expect(described_class.sixel_dimensions(source)).to eq([17, 11])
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
        padding = ' ' * ((16 * 1024) - first.bytesize)
        source = StringIO.new("\ePq#{padding}#{first}#{second}")

        expect(described_class.sixel_dimensions(source)).to eq(dimensions)
        expect(source.pos).to eq(source.size)
      end
    end

    it 'skips oversized palette and unused attribute fields' do
      digits = '9' * (64 * 1024)
      source = StringIO.new("\x90q\"#{digits};#{digits};17;11;#{digits}##{digits}!12~\x9c".b)

      expect(described_class.sixel_dimensions(source)).to eq([17, 11])
    end

    it 'bounds significant numeric parameters even when they span several blocks' do
      digits = '9' * (64 * 1024)
      source = StringIO.new("\ePq!#{digits}~\e\\")

      expect { described_class.sixel_dimensions(source) }
        .to raise_error(TerminalImage::ImageTooLarge, /#{(2**63) - 1}x6 exceeds/)
    end

    it 'discards pending attributes at end of input' do
      source = StringIO.new("\ePq~\"1;1;17;11")

      expect(described_class.sixel_dimensions(source)).to eq([1, 6])
    end
  end
end
