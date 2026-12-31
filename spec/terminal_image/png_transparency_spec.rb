# frozen_string_literal: true

RSpec.describe 'PNG transparency samples' do
  def keyed_png(depth, key)
    mode = key.size == 1 ? ChunkyPNG::COLOR_GRAYSCALE : ChunkyPNG::COLOR_TRUECOLOR
    image = ChunkyPNG::Image.new(2, 1, [ChunkyPNG::Color::BLACK, ChunkyPNG::Color::WHITE])
    stream = image.to_datastream(color_mode: mode, bit_depth: depth)
    stream.transparency_chunk = ChunkyPNG::Chunk::Transparency.new('tRNS', key.pack('n*'))
    StringIO.new(stream.to_blob)
  end

  [
    [1, [2]], [2, [4]], [4, [16]], [8, [256]],
    [8, [256, 0, 0]], [8, [0, 256, 0]], [8, [0, 0, 256]]
  ].each do |depth, key|
    context "with a #{depth}-bit image and tRNS key #{key}" do
      it 'rejects the key before emitting ANSI rows' do
        rows = []
        expect { TerminalImage::AnsiEncoder.each_row(keyed_png(depth, key)) { |row| rows << row } }
          .to raise_error(ChunkyPNG::ExpectationFailed, /tRNS sample .*#{depth}-bit/)
        expect(rows).to be_empty
      end

      it 'rejects the key before yielding a resized Kitty preview' do
        expect { TerminalImage::KittyEncoder.prepare(keyed_png(depth, key), [1, 1]) { raise 'Unexpected preview' } }
          .to raise_error(ChunkyPNG::ExpectationFailed, /tRNS sample .*#{depth}-bit/)
      end
    end
  end

  [[1, [1]], [2, [3]], [4, [15]], [8, [255]], [8, [255, 255, 255]]].each do |depth, key|
    it "makes only black transparent for the minimum #{depth}-bit key with #{key.size} samples" do
      expect(TerminalImage::AnsiEncoder.encode(keyed_png(depth, Array.new(key.size, 0)), width: 2))
        .to eq("\e[49m \e[38;2;255;255;255m▀\e[0m")
    end

    it "makes only white transparent for the maximum #{depth}-bit key #{key}" do
      expect(TerminalImage::AnsiEncoder.encode(keyed_png(depth, key), width: 2))
        .to eq("\e[38;2;0;0;0m\e[49m▀ \e[0m")
    end
  end
end
