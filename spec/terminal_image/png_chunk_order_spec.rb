# frozen_string_literal: true

RSpec.describe 'PNG palette and transparency chunks' do
  def png(color, sequence)
    pixel, transparency = {
      ChunkyPNG::COLOR_INDEXED => [[0], [0]],
      ChunkyPNG::COLOR_GRAYSCALE => [[0], [0, 0]],
      ChunkyPNG::COLOR_GRAYSCALE_ALPHA => [[0, 255], [0, 0]],
      ChunkyPNG::COLOR_TRUECOLOR => [[0, 0, 0], [0] * 6],
      ChunkyPNG::COLOR_TRUECOLOR_ALPHA => [[0, 0, 0, 255], [0] * 6]
    }.fetch(color)
    chunks = {
      palette: ['PLTE', "\xff\x00\x00".b],
      transparency: ['tRNS', transparency.pack('C*')],
      empty: ['IDAT', ''.b],
      data: ['IDAT', Zlib.deflate([0, *pixel, *pixel].pack('C*'))]
    }
    header = [2, 1, 8, color, 0, 0, 0].pack('NNC5')
    io = StringIO.new(''.b)
    io << ChunkyPNG::Datastream::SIGNATURE
    [['IHDR', header], *chunks.fetch_values(*sequence), ['IEND', ''.b]].each do |type, content|
      ChunkyPNG::Chunk::Generic.new(type, content).write(io)
    end
    io.rewind
    io
  end

  shared_examples 'invalid PNG metadata' do |color, sequence, error|
    context "with #{sequence.join(', ')} for color type #{color}" do
      it 'rejects the PNG before emitting ANSI rows' do
        rows = []
        expect { TerminalImage::AnsiEncoder.each_row(png(color, sequence)) { |row| rows << row } }
          .to raise_error(ChunkyPNG::ExpectationFailed, error)
        expect(rows).to be_empty
      end

      it 'rejects the PNG before decoding rows for local Kitty resizing' do
        expect(TerminalImage::PngPreviewDecoder).not_to receive(:each_row)
        expect { TerminalImage::KittyEncoder.prepare(png(color, sequence), [1, 1]) { raise 'Unexpected preview' } }
          .to raise_error(ChunkyPNG::ExpectationFailed, error)
      end
    end
  end

  {
    %i[palette palette data] => /Duplicate PLTE/,
    %i[palette transparency transparency data] => /Duplicate tRNS/,
    %i[data palette] => /PLTE must precede IDAT/,
    %i[palette data transparency] => /tRNS must precede IDAT/,
    %i[empty palette data] => /PLTE must precede IDAT/,
    %i[transparency palette data] => /tRNS must follow PLTE/
  }.each do |sequence, error|
    include_examples 'invalid PNG metadata', ChunkyPNG::COLOR_INDEXED, sequence, error
  end

  [ChunkyPNG::COLOR_GRAYSCALE, ChunkyPNG::COLOR_GRAYSCALE_ALPHA].each do |color|
    include_examples 'invalid PNG metadata', color, %i[palette data], /PLTE.*color type #{color}/
  end

  [ChunkyPNG::COLOR_GRAYSCALE_ALPHA, ChunkyPNG::COLOR_TRUECOLOR_ALPHA].each do |color|
    include_examples 'invalid PNG metadata', color, %i[transparency data], /tRNS.*color type #{color}/
  end

  [
    [ChunkyPNG::COLOR_INDEXED, %i[palette data], 0xff0000ff],
    [ChunkyPNG::COLOR_INDEXED, %i[palette transparency data], 0xff000000],
    [ChunkyPNG::COLOR_TRUECOLOR, %i[palette data], 0x000000ff],
    [ChunkyPNG::COLOR_TRUECOLOR_ALPHA, %i[palette data], 0x000000ff],
    [ChunkyPNG::COLOR_GRAYSCALE, %i[transparency data], 0x00000000],
    [ChunkyPNG::COLOR_TRUECOLOR, %i[transparency data], 0x00000000]
  ].each do |color, sequence, pixel|
    it "preserves color and alpha with #{sequence.join(', ')} for color type #{color}" do
      expected = ChunkyPNG::Image.new(1, 1, pixel)
      ansi = TerminalImage::AnsiEncoder
      expect(ansi.encode(png(color, sequence), width: 1))
        .to eq(ansi.encode(StringIO.new(expected.to_blob(color_mode: ChunkyPNG::COLOR_TRUECOLOR_ALPHA))))

      TerminalImage::KittyEncoder.prepare(png(color, sequence), [1, 1]) do |file|
        expect(ChunkyPNG::Image.from_io(file)).to eq(expected)
      end
    end
  end
end
