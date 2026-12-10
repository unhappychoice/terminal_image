# frozen_string_literal: true

require 'terminal_image'
require 'stringio'
require 'timeout'

RSpec.describe TerminalImage::SixelEncoder do
  describe '.ppm_dimensions' do
    it 'reads a one-mebibyte comment in blocks and restores the input position' do
      source = StringIO.new("P6\n##{'x' * (1024 * 1024)}\n1 1\n255\n\xff\0\0".b)
      source.pos = 5
      allow(source).to receive(:read).and_call_original

      expect(described_class.ppm_dimensions(source)).to eq([1, 1])
      expect(source).to have_received(:read).at_most(257).times
      expect(source.pos).to eq(5)
    end

    {
      'width' => ["P6\n", '1', "23# comment\n45 255\n"],
      'height' => ["P6\n123 ", '4', "5 255\n"],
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

        expect(described_class.ppm_dimensions(source)).to eq([123, 45])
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

        expect(described_class.ppm_dimensions(source)).to be_nil
        expect(source.pos).to eq(2)
      end
    end
  end

  it 'reports a truncated 16-bit PPM raster and restores the input position' do
    source = StringIO.new("P6\n1 1\n65535\n\xff\xff\0\0".b)
    source.pos = 3

    expect { TerminalImage.encode(source, sixel: true) }
      .to raise_error(TerminalImage::ConversionError, 'Truncated 16-bit PPM raster')
    expect(source.pos).to eq(3)
  end

  [nil, [2, 1]].each do |size|
    context "with preview size #{size.inspect}" do
      let(:options) { size ? { sixel: true, size: size } : { sixel: true } }
      let(:gif_path) { 'spec/files/looping.gif' }

      before do
        allow(TerminalImage::PreviewSize).to receive(:window_size).and_return([24, 80, 640, 384])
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
