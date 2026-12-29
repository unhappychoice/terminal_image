# frozen_string_literal: true

RSpec.describe 'Indexed PNG palette and transparency sizes' do
  def indexed_png(depth, palette, alpha, last_index: 0)
    header = [4, 1, depth, ChunkyPNG::COLOR_INDEXED, 0, 0, 0].pack('NNC5')
    pixels = [0, 0, last_index, last_index].map { |index| index.to_s(2).rjust(depth, '0') }.join
    data = Zlib.deflate("\x00".b + [pixels].pack('B*'))
    io = StringIO.new(''.b)
    io << ChunkyPNG::Datastream::SIGNATURE
    [['IHDR', header], ['PLTE', palette], ['tRNS', alpha], ['IDAT', data], ['IEND', ''.b]].each do |type, content|
      ChunkyPNG::Chunk::Generic.new(type, content).write(io)
    end
    io.rewind
    io
  end

  def expect_rejection(png, error)
    rows = []
    expect { TerminalImage::AnsiEncoder.each_row(png) { |row| rows << row } }
      .to raise_error(ChunkyPNG::ExpectationFailed, error)
    expect(rows).to be_empty

    png.rewind
    expect(TerminalImage::PngPreviewDecoder).not_to receive(:each_row)
    expect { TerminalImage::KittyEncoder.prepare(png, [2, 1]) { raise 'Unexpected preview' } }
      .to raise_error(ChunkyPNG::ExpectationFailed, error)
  end

  [1, 2, 4].each do |depth|
    context "with a #{depth}-bit palette" do
      let(:limit) { 2**depth }
      let(:red) { "\xff\x00\x00".b }

      it 'rejects more entries than the bit depth allows' do
        expect_rejection(indexed_png(depth, red * (limit + 1), "\x00".b), /PLTE.*bit depth/)
      end

      it 'rejects more alpha values than palette entries' do
        expect_rejection(indexed_png(depth, red, "\x00\x00".b), /tRNS.*palette/)
      end

      it 'preserves explicit and implicit alpha at the palette limit' do
        palette = (red * (limit - 1)) + "\x00\xff\x00".b
        png = indexed_png(depth, palette, "\x80".b, last_index: limit - 1)
        expected = ChunkyPNG::Image.new(2, 1, [0xff000080, 0x00ff00ff])
        ansi = TerminalImage::AnsiEncoder
        expect(ansi.encode(png, width: 2))
          .to eq(ansi.encode(StringIO.new(expected.to_blob(color_mode: ChunkyPNG::COLOR_TRUECOLOR_ALPHA))))

        png.rewind
        TerminalImage::KittyEncoder.prepare(png, [2, 1]) do |file|
          expect(ChunkyPNG::Image.from_io(file)).to eq(expected)
        end
      end
    end
  end
end
