# frozen_string_literal: true

RSpec.describe 'PNG palette and transparency order' do
  def indexed_png(*sequence)
    chunks = {
      palette: ['PLTE', "\xff\x00\x00".b],
      transparency: ['tRNS', "\x00".b],
      empty: ['IDAT', ''.b],
      data: ['IDAT', Zlib.deflate("\x00\x00\x00".b)]
    }
    header = [2, 1, 8, ChunkyPNG::COLOR_INDEXED, 0, 0, 0].pack('NNC5')
    io = StringIO.new(''.b)
    io << ChunkyPNG::Datastream::SIGNATURE
    [['IHDR', header], *chunks.fetch_values(*sequence), ['IEND', ''.b]].each do |type, content|
      ChunkyPNG::Chunk::Generic.new(type, content).write(io)
    end
    io.rewind
    io
  end

  {
    %i[palette palette data] => /Duplicate PLTE/,
    %i[palette transparency transparency data] => /Duplicate tRNS/,
    %i[data palette] => /PLTE must precede IDAT/,
    %i[palette data transparency] => /tRNS must precede IDAT/,
    %i[empty palette data] => /PLTE must precede IDAT/,
    %i[transparency palette data] => /tRNS must follow PLTE/
  }.each do |sequence, error|
    context "with #{sequence.join(', ')}" do
      it 'rejects the PNG before emitting ANSI rows' do
        rows = []
        expect { TerminalImage::AnsiEncoder.each_row(indexed_png(*sequence)) { |row| rows << row } }
          .to raise_error(ChunkyPNG::ExpectationFailed, error)
        expect(rows).to be_empty
      end

      it 'rejects the PNG before decoding rows for local Kitty resizing' do
        expect(TerminalImage::PngPreviewDecoder).not_to receive(:each_row)
        expect { TerminalImage::KittyEncoder.prepare(indexed_png(*sequence), [1, 1]) { raise 'Unexpected preview' } }
          .to raise_error(ChunkyPNG::ExpectationFailed, error)
      end
    end
  end

  { %i[palette data] => 0xff0000ff, %i[palette transparency data] => 0xff000000 }.each do |sequence, pixel|
    it "preserves indexed color and alpha with #{sequence.join(', ')}" do
      expected = ChunkyPNG::Image.new(1, 1, pixel)
      ansi = TerminalImage::AnsiEncoder
      expect(ansi.encode(indexed_png(*sequence), width: 1))
        .to eq(ansi.encode(StringIO.new(expected.to_blob(color_mode: ChunkyPNG::COLOR_TRUECOLOR_ALPHA))))

      TerminalImage::KittyEncoder.prepare(indexed_png(*sequence), [1, 1]) do |file|
        expect(ChunkyPNG::Image.from_io(file)).to eq(expected)
      end
    end
  end
end
