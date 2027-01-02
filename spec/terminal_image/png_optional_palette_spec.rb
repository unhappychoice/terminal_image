# frozen_string_literal: true

RSpec.describe 'Optional PNG palettes' do
  def png(palette = nil)
    stream = source.to_datastream(color_mode: color_mode)
    stream.palette_chunk = ChunkyPNG::Chunk::Palette.new('PLTE', palette) if palette
    StringIO.new(stream.to_blob)
  end

  def resized_png(input)
    TerminalImage::KittyEncoder.prepare(input, [1, 1]) { |file| ChunkyPNG::Image.from_io(file) }
  end

  { RGB: ChunkyPNG::COLOR_TRUECOLOR, RGBA: ChunkyPNG::COLOR_TRUECOLOR_ALPHA }.each do |name, mode|
    context "with #{name} pixels" do
      let(:color_mode) { mode }
      let(:source) { ChunkyPNG::Image.new(2, 1, 0xff0000ff) }

      [''.b, "\x00\xff".b, "\x00\xff\x00\xff".b].each do |palette|
        it "rejects a #{palette.bytesize}-byte palette before emitting ANSI rows" do
          rows = []
          expect { TerminalImage::AnsiEncoder.each_row(png(palette)) { |row| rows << row } }
            .to raise_error(ChunkyPNG::ExpectationFailed, /Invalid PNG palette length/)
          expect(rows).to be_empty
        end

        it "rejects a #{palette.bytesize}-byte palette before emitting a resized Kitty preview" do
          expect { TerminalImage::KittyEncoder.prepare(png(palette), [1, 1]) { raise 'Unexpected preview' } }
            .to raise_error(ChunkyPNG::ExpectationFailed, /Invalid PNG palette length/)
        end
      end

      [1, 256].each do |entries|
        it "renders the same preview with or without a #{entries}-entry palette" do
          palette = "\x00\xff\x00".b * entries
          ansi = TerminalImage::AnsiEncoder
          expect(ansi.encode(png(palette))).to eq(ansi.encode(png))
          expect(resized_png(png(palette))).to eq(resized_png(png))
        end
      end
    end
  end
end
