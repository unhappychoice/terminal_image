# frozen_string_literal: true

require 'stringio'

RSpec.describe 'Sixel GIF input' do
  def composed_image(data)
    input = StringIO.new(data)
    frame = TerminalImage::SixelInputSize.read_header(input)
    expect(frame.partial?(input)).to be(true)
    output = StringIO.new(''.b)
    frame.write_canvas(output)
    ChunkyPNG::Image.from_blob(output.string)
  end

  it 'uses the global background and stops after the first frame' do
    image = composed_image(File.binread('spec/files/offset-opaque.gif'))
    expect(image[0, 0]).to eq(ChunkyPNG::Color.rgb(0, 255, 0))
    expect(image[4, 4]).to eq(ChunkyPNG::Color.rgb(255, 0, 0))
    expect(image[6, 6]).to eq(image[0, 0])
  end

  it 'preserves transparency inside and outside the frame' do
    image = composed_image(File.binread('spec/files/offset-transparent.gif'))
    expect(image.pixels.tally).to eq(ChunkyPNG::Color::TRANSPARENT => 99, ChunkyPNG::Color.rgb(255, 0, 0) => 1)
  end

  it 'uses the local palette and restores interlaced rows across data sub-blocks' do
    gif = 'GIF87a'.b + [3, 4, 0x80, 1, 0].pack('v2C3') + [0, 0, 0, 0, 255, 0].pack('C*')
    gif << ',' << [1, 0, 1, 4, 0xc0].pack('v4C') << [255, 0, 0, 0, 0, 255].pack('C*')
    # Three-bit codes: clear, red, clear, blue, clear, red, clear, blue, end.
    gif << [2, 1, 0x04, 3, 0x43, 0x30, 5, 0, 0x3b].pack('C*')
    image = composed_image(gif)
    expect(image.column(1)).to eq(([ChunkyPNG::Color.rgb(255, 0, 0)] * 2) + ([ChunkyPNG::Color.rgb(0, 0, 255)] * 2))
    expect(image.column(0)).to eq([ChunkyPNG::Color.rgb(0, 255, 0)] * 4)
  end

  it 'rejects an undefined color below the transparent index' do
    gif = 'GIF89a'.b + [2, 1, 0x80, 0, 0].pack('v2C3') + [0, 0, 0, 255, 0, 0].pack('C*')
    gif << [0x21, 0xf9, 4, 1, 0, 0, 3, 0].pack('C*')
    gif << ',' << [0, 0, 1, 1, 0].pack('v4C')
    # Three-bit codes: clear, undefined color 2, end.
    gif << [2, 2, 0x54, 0x01, 0, 0x3b].pack('C*')

    expect { composed_image(gif) }.to raise_error(TerminalImage::ConversionError, 'Invalid GIF color')
  end

  it 'rejects truncated frame data before launching img2sixel' do
    gif = File.binread('spec/files/looping.gif')
    gif[6, 4] = [20, 15].pack('v2')
    expect(Process).not_to receive(:spawn)
    expect { TerminalImage.encode(StringIO.new(gif.byteslice(0, gif.index(',') + 13)), sixel: true) }
      .to raise_error(TerminalImage::ConversionError, /Truncated GIF/)
  end
end
