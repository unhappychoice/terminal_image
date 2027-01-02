# frozen_string_literal: true

require 'objspace'
require 'stringio'
require 'terminal_image'

RSpec.describe 'PNG preview decoding' do
  let(:encoder) { TerminalImage::AnsiEncoder }
  let(:colors) do
    [
      ChunkyPNG::Color.rgb(255, 0, 0),
      ChunkyPNG::Color.rgba(0, 255, 0, 127),
      ChunkyPNG::Color.rgba(0, 0, 255, 128),
      ChunkyPNG::Color::TRANSPARENT
    ]
  end
  let(:image) do
    ChunkyPNG::Image.new(15, 11, Array.new(165) do |index|
      y, x = index.divmod(15)
      colors[(x ^ y ^ (y / 2)) % colors.length]
    end)
  end

  describe 'full-width RGB8 scanlines' do
    let(:source) { ChunkyPNG::Image.new(2, 4, colors.first) }
    let(:blob) { source.to_blob(color_mode: ChunkyPNG::COLOR_TRUECOLOR, filtering: ChunkyPNG::FILTER_SUB) }
    let(:stream) { TerminalImage.const_get(:BoundedPngDatastream).from_io(StringIO.new(blob)) }
    let(:decoder) { TerminalImage.const_get(:PngPixelDecoder).build(stream, 3) }
    let(:scanline) { TerminalImage.const_get(:PngScanline).new(7, 3) }

    it 'decodes alternating Sub rows directly from both offsets of the same buffer' do
      data = (1..4).map { |n| [1, n, 2, 3, 4, 5, 6].pack('C*') }.join
      storage = nil
      4.times do |row|
        scanline.decode(data, row * 7, row, true) do |buffer, offset|
          storage ||= buffer
          expect(decoder).to receive(:decode_row_pixels).with(equal(storage), (row % 2) * 7, 2).and_call_original
          expect(decoder.decode_full_row(buffer, offset, 7, 2))
            .to eq([ChunkyPNG::Color.rgb(row + 1, 2, 3), ChunkyPNG::Color.rgb(row + 5, 7, 9)])
        end
      end
    end

    it 'decodes an unfiltered final row ending at the source boundary' do
      data = [0, 1, 2, 3, 4, 5, 6].pack('C*').freeze
      scanline.decode(data, 0, 0, true, final: true) do |buffer, offset|
        expect(decoder.decode_full_row(buffer, offset, 7, 2))
          .to eq([ChunkyPNG::Color.rgb(1, 2, 3), ChunkyPNG::Color.rgb(4, 5, 6)])
      end
    end

    it 'decodes all rows at the exact budget including the trailing byte' do
      stub_const('TerminalImage::BoundedPngDatastream::SCANLINE_MEMORY_BUDGET', (5 * 7) + 1)

      expect(TerminalImage::PngPreviewDecoder.decode(stream, 2, 4).pixels).to eq(source.pixels)
    end

    it 'includes the trailing byte in the scanline budget before inflation' do
      stub_const('TerminalImage::BoundedPngDatastream::SCANLINE_MEMORY_BUDGET', 5 * 7)
      expect(Zlib::Inflate).not_to receive(:new)

      expect { TerminalImage::PngPreviewDecoder.decode(stream, 2, 4) }
        .to raise_error(TerminalImage::ImageTooLarge, /PNG scanline exceeds/)
    end
  end

  describe 'indexed PNG palettes' do
    let(:source) { ChunkyPNG::Image.new(2, 1, colors.first) }
    let(:stream) { source.to_datastream(color_mode: ChunkyPNG::COLOR_INDEXED, bit_depth: 8) }

    def expect_palette_error(blob, message)
      [2, 1].each do |width|
        expect { encoder.encode(StringIO.new(blob), width: width) }
          .to raise_error(ChunkyPNG::ExpectationFailed, message)
      end
      expect { TerminalImage::KittyEncoder.prepare(StringIO.new(blob), [1, 1]) }
        .to raise_error(ChunkyPNG::ExpectationFailed, message)
    end

    it 'rejects a missing palette' do
      stream.palette_chunk = nil
      expect_palette_error(stream.to_blob, /Missing PNG palette/)
    end

    it 'rejects empty and incomplete palette entries' do
      [''.b, "\xff\x00".b].each do |content|
        stream.palette_chunk.content = content
        expect_palette_error(stream.to_blob, /Invalid PNG palette/)
      end
    end

    it 'rejects an undefined palette index in full and sampled rows' do
      stream.data_chunks = [ChunkyPNG::Chunk::ImageData.new('IDAT', Zlib.deflate("\x00\x00\x01".b))]
      expect_palette_error(stream.to_blob, /Invalid PNG palette index/)
    end

    it 'preserves a transparent palette entry in the sampled column' do
      source[1, 0] = ChunkyPNG::Color::TRANSPARENT
      blob = stream.to_blob
      expect(encoder.encode(StringIO.new(blob), width: 1)).to eq("\e[49m \e[0m")
      resized = TerminalImage::KittyEncoder.prepare(StringIO.new(blob), [1, 1]) { |png| ChunkyPNG::Image.from_io(png) }
      expect(resized[0, 0]).to eq(ChunkyPNG::Color::TRANSPARENT)
    end
  end

  it 'checks source dimensions before inflating PNG scanlines' do
    stream = image.to_datastream
    stream.header_chunk.width = stream.header_chunk.height = 8000
    expect(Zlib::Inflate).not_to receive(:new)

    expect { TerminalImage.const_get(:BoundedPngDatastream).from_io(StringIO.new(stream.to_blob)) }
      .to raise_error(TerminalImage::ImageTooLarge,
                      '8000x8000 exceeds the 50000000 pixel limit for local raster processing')
  end

  %i[width height].each do |dimension|
    it "rejects a zero PNG source #{dimension} before starting the preview decoder" do
      stream = image.to_datastream
      stream.header_chunk.public_send("#{dimension}=", 0)
      expect(TerminalImage::PngDownsampler).not_to receive(:new)
      expect(Zlib::Inflate).not_to receive(:new)

      expect { encoder.encode(StringIO.new(stream.to_blob), width: 1) }
        .to raise_error(ChunkyPNG::ExpectationFailed, /Invalid PNG dimensions/)
    end
  end

  shared_examples 'an invalid PNG header' do |error, message|
    before do
      expect(TerminalImage::PngDownsampler).not_to receive(:new)
      expect(ChunkyPNG::Image).not_to receive(:from_datastream)
      expect(Zlib::Inflate).not_to receive(:new)
    end

    it 'rejects the header before encoding ANSI or resizing for Kitty' do
      expect { TerminalImage.encode(StringIO.new(blob), sixel: false) }.to raise_error(error, message)
      expect { TerminalImage::KittyEncoder.prepare(StringIO.new(blob), [2, 2]) }.to raise_error(error, message)
    end

    it 'rejects the header before writing any ANSI rows' do
      expect do
        expect { TerminalImage.show(StringIO.new(blob), sixel: false) }.to raise_error(error, message)
      end.not_to output.to_stdout
    end
  end

  [8, 10, 14].each do |length|
    context "with an IHDR of #{length} bytes" do
      let(:blob) do
        stream = image.to_datastream(color_mode: ChunkyPNG::COLOR_TRUECOLOR)
        header = stream.header_chunk
        allow(header).to receive(:content).and_return(header.content.ljust(length, "\0").byteslice(0, length))
        stream.to_blob
      end

      include_examples 'an invalid PNG header', ChunkyPNG::ExpectationFailed,
                       "Invalid IHDR length: expected 13 bytes, got #{length}"
    end
  end

  { compression: 1, filtering: 1, interlace: 2 }.each do |field, value|
    context "with PNG #{field} method #{value}" do
      let(:blob) do
        stream = image.to_datastream
        stream.header_chunk.public_send("#{field}=", value)
        stream.to_blob
      end

      include_examples 'an invalid PNG header', ChunkyPNG::NotSupported, "Invalid PNG #{field} method: #{value}"
    end
  end

  it 'applies the Adam7 raster budget to fitted pixels independently of streamed row limits' do
    stub_const('TerminalImage::PngDownsampler::ADAM7_MEMORY_BUDGET', 4 * 3 * 8)
    blob = image.to_blob(interlace: true)
    expected = encoder.encode(StringIO.new(image.to_blob), width: 4)

    expect(encoder.encode(StringIO.new(blob), width: 4)).to eq(expected)
    expect { encoder.encode(StringIO.new(blob), width: 5) }.to raise_error(TerminalImage::ImageTooLarge, /Adam7/)
    expect { encoder.encode(StringIO.new(image.to_blob), width: 5) }.not_to raise_error
  end

  it 'rejects invalid target dimensions before starting the preview decoder' do
    stream = TerminalImage.const_get(:BoundedPngDatastream).from_io(StringIO.new(image.to_blob))
    expect(TerminalImage::PngDownsampler).not_to receive(:new)

    expect { TerminalImage::PngPreviewDecoder.each_row(stream, 0, 1).to_a }
      .to raise_error(ChunkyPNG::ExpectationFailed, 'Invalid PNG preview dimensions: 0x1')
    expect { TerminalImage::PngPreviewDecoder.decode(stream, 1, 0) }
      .to raise_error(ChunkyPNG::ExpectationFailed, 'Invalid PNG preview dimensions: 1x0')
  end

  it 'reconstructs shared packed bytes once and reads samples on both sides of a byte boundary' do
    stream = ChunkyPNG::Image.new(12, 1, ChunkyPNG::Color::BLACK).to_datastream(color_mode: ChunkyPNG::COLOR_GRAYSCALE)
    stream.header_chunk.depth = 2
    decoder = TerminalImage.const_get(:PngPixelDecoder).build(stream, 1)
    columns = [2, 3, 4]
    sampling = TerminalImage.const_get(:PngSampling)
    expect(sampling.sparse_byte_positions(columns, 2, 1, 3)).to eq([1, 2])

    buffer = "prefix\x00\x06\xc0\x00".b
    expected = [85, 170, 255].map { |value| ChunkyPNG::Color.grayscale(value) }
    expect(decoder.decode_sample(buffer, 6, columns)).to eq(expected)
  end

  it 'enumerates the bytes of selected RGB pixels only when needed' do
    columns = Enumerator.new(2) do |samples|
      samples << 1
      raise 'Read beyond the first pixel'
    end
    positions = TerminalImage.const_get(:PngSampling).sparse_byte_positions(columns, 8, 3, 12)

    expect(positions.enum_for(:each).take(3)).to eq([4, 5, 6])
  end

  it 'samples RGB8 pixels at a nonzero row offset without slicing the source string' do
    stream = image.to_datastream(color_mode: ChunkyPNG::COLOR_TRUECOLOR)
    decoder = TerminalImage.const_get(:PngPixelDecoder).build(stream, 3)
    buffer = "prefix\x00\xff\x00\x00\x00\xff\x00\x00\x00\xff".b
    expect(buffer).not_to receive(:byteslice)

    expected = [ChunkyPNG::Color.rgb(255, 0, 0), ChunkyPNG::Color.rgb(0, 0, 255)]
    expect(decoder).to receive(:decode_row_pixels).with(have_attributes(bytesize: 8), 0, 2).and_call_original
    expect(decoder.decode_sample(buffer, 6, [0, 2])).to eq(expected)
  end

  it 'decodes full and sampled RGB16 rows without padding when there is no transparency key' do
    stream = ChunkyPNG::Image.new(3, 1, colors.first).to_datastream(color_mode: ChunkyPNG::COLOR_TRUECOLOR)
    stream.header_chunk.depth = 16
    decoder = TerminalImage.const_get(:PngPixelDecoder).build(stream, 6)
    buffer = "prefix\x00".b + [65535, 0, 0, 0, 65535, 0, 0, 0, 65535].pack('n*')
    expected = [ChunkyPNG::Color.rgb(255, 0, 0), ChunkyPNG::Color.rgb(0, 255, 0), ChunkyPNG::Color.rgb(0, 0, 255)]

    expect(buffer).not_to receive(:byteslice)
    expect(decoder.decode_full_row(buffer, 6, buffer.bytesize - 6, 3)).to eq(expected)
    expect(decoder).to receive(:decode_row_pixels).with(have_attributes(bytesize: 13), 0, 2).and_call_original
    expect(decoder.decode_sample(buffer, 6, [0, 2])).to eq(expected.values_at(0, 2))
  end

  [false, true].each do |interlace|
    it "preserves ANSI and Kitty previews (interlace: #{interlace})" do
      options = { color_mode: ChunkyPNG::COLOR_TRUECOLOR_ALPHA }
      blob = image.to_blob(**options, interlace: interlace)
      resized = image.resample_nearest_neighbor(4, 3)
      expected = [[15, image], [4, resized]].map do |width, reference|
        encoder.encode(StringIO.new(reference.to_blob(**options)), width: width)
      end
      stream_class = TerminalImage.const_get(:BoundedPngDatastream)
      expect(stream_class).to receive(:from_io).exactly(3).times.and_wrap_original do |read, io|
        read.call(io).tap do |stream|
          expect(stream).not_to respond_to(:imagedata)
          expect(stream).to receive(:each_scanline).once.and_call_original
        end
      end

      expect(encoder.encode(StringIO.new(blob), width: 15)).to eq(expected.first)
      expect(encoder.encode(StringIO.new(blob), width: 4)).to eq(expected.last)
      expect_kitty_resize(blob, image)

      source = StringIO.new(blob)
      expect { |block| TerminalImage::KittyEncoder.prepare(source, [16, 12], &block) }.to yield_with_args(source)
    end
  end

  { 'non-interlaced' => false, 'Adam7' => true }.each do |format, interlace|
    [[1, 2], [2, 1]].each do |width, height|
      it "rejects a #{width} × #{height} preview of a 1 × 1 #{format} PNG before sampling" do
        blob = ChunkyPNG::Image.new(1, 1, colors.first).to_blob(interlace: interlace)
        stream = TerminalImage.const_get(:BoundedPngDatastream).from_io(StringIO.new(blob))
        expect(TerminalImage::PngDownsampler).not_to receive(:new)

        message = "Invalid PNG preview dimensions: #{width}x#{height}"
        expect { TerminalImage::PngPreviewDecoder.each_row(stream, width, height).to_a }
          .to raise_error(ChunkyPNG::ExpectationFailed, message)
        expect { TerminalImage::PngPreviewDecoder.decode(stream, width, height) }
          .to raise_error(ChunkyPNG::ExpectationFailed, message)
      end
    end

    [1, 2, 4].each do |depth|
      it "samples #{format} #{depth}-bit indexed PNGs across byte boundaries" do
        pixels = Array.new(19 * 11) do |index|
          value = (index ^ (index / 5)) % (1 << depth)
          ChunkyPNG::Color.rgb(value * 17, 0, 255)
        end
        source = ChunkyPNG::Image.new(19, 11, pixels)
        blob = source.to_blob(color_mode: ChunkyPNG::COLOR_INDEXED, bit_depth: depth, interlace: interlace)
        stream = TerminalImage.const_get(:BoundedPngDatastream).from_io(StringIO.new(blob))

        expect(stream.header_chunk.depth).to eq(depth)
        expect(TerminalImage::PngPreviewDecoder.decode(stream, 11, 7).pixels)
          .to eq(source.resample_nearest_neighbor(11, 7).pixels)
      end
    end

    it "rejects an oversized #{format} scanline before inflating for ANSI or Kitty" do
      stream = image.to_datastream(color_mode: ChunkyPNG::COLOR_TRUECOLOR_ALPHA, interlace: interlace)
      # A full-width RGBA16 row just exceeds the budget with both scratch rows.
      stream.header_chunk.width = 1_398_102
      stream.header_chunk.height = interlace ? 2 : 1
      stream.header_chunk.depth = 16
      blob = stream.to_blob
      expect(Zlib::Inflate).not_to receive(:new)

      expect { encoder.encode(StringIO.new(blob), width: 1) }
        .to raise_error(TerminalImage::ImageTooLarge, /PNG scanline exceeds/)
      expect { TerminalImage::KittyEncoder.prepare(StringIO.new(blob), [2, 2]) }
        .to raise_error(TerminalImage::ImageTooLarge, /PNG scanline exceeds/)
    end
  end

  { grayscale: ChunkyPNG::COLOR_GRAYSCALE, indexed: ChunkyPNG::COLOR_INDEXED }.each do |format, color|
    it "rejects wide 1-bit #{format} preview rows before inflating for ANSI and Kitty" do
      source = ChunkyPNG::Image.new(8, 1, ChunkyPNG::Color::BLACK)
      stream = source.to_datastream(color_mode: color, bit_depth: 1)
      stream.header_chunk.width = 40_000_000
      stream.data_chunks = ChunkyPNG::Chunk::ImageData.split_in_chunks("\x00".b * 5_000_001)
      blob = stream.to_blob
      expect(Zlib::Inflate).not_to receive(:new)

      expect { encoder.each_row(StringIO.new(blob), width: 30_000_000, &:itself) }
        .to raise_error(TerminalImage::ImageTooLarge, /decoded row budget/)
      expect { TerminalImage::KittyEncoder.prepare(StringIO.new(blob), [30_000_000, 1]) }
        .to raise_error(TerminalImage::ImageTooLarge, /decoded row budget/)
    end
  end

  it 'counts the decoded slots, packed RGBA bytes and filter byte at the fitted width' do
    blob = image.to_blob(color_mode: ChunkyPNG::COLOR_INDEXED, bit_depth: 2)
    expected = image.resample_nearest_neighbor(4, 3)
    budget = 1 + (4 * (8 + 4))
    stub_const('TerminalImage::PngDownsampler::ROW_MEMORY_BUDGET', budget)

    resized = TerminalImage::KittyEncoder.prepare(StringIO.new(blob), [4, 3]) { |png| ChunkyPNG::Image.from_io(png) }
    expect(resized).to eq(expected)
    expect(encoder.encode(StringIO.new(blob), width: 4)).to eq(encoder.encode(StringIO.new(expected.to_blob), width: 4))

    stub_const('TerminalImage::PngDownsampler::ROW_MEMORY_BUDGET', budget - 1)
    expect { TerminalImage::KittyEncoder.prepare(StringIO.new(blob), [4, 3]) }
      .to raise_error(TerminalImage::ImageTooLarge, /decoded row budget/)
  end

  it 'rejects oversized non-interlaced scanlines before mapping columns for ANSI and Kitty' do
    stream = image.to_datastream(color_mode: ChunkyPNG::COLOR_TRUECOLOR_ALPHA, bit_depth: 8)
    stream.header_chunk.width = 12_000_000
    stream.header_chunk.height = 1
    blob = stream.to_blob
    expect(TerminalImage.const_get(:PngSampling)).not_to receive(:indices)

    expect { encoder.encode(StringIO.new(blob), width: 2_000_000) }
      .to raise_error(TerminalImage::ImageTooLarge, /PNG scanline exceeds/)
    expect { TerminalImage::KittyEncoder.prepare(StringIO.new(blob), [2_000_000, 1]) }
      .to raise_error(TerminalImage::ImageTooLarge, /PNG scanline exceeds/)
  end

  it 'rejects mixed Average and sampled Up rows before inflating ANSI and Kitty previews' do
    stream = image.to_datastream(color_mode: ChunkyPNG::COLOR_TRUECOLOR_ALPHA)
    stream.header_chunk.width = 1_250_000
    stream.header_chunk.height = 2
    stream.header_chunk.depth = 16
    row = "\x00".b * (stream.header_chunk.width * 8)
    data = ChunkyPNG::FILTER_AVERAGE.chr << row << ChunkyPNG::FILTER_UP.chr << row
    stream.data_chunks = ChunkyPNG::Chunk::ImageData.split_in_chunks(data)
    blob = stream.to_blob
    expect(Zlib::Inflate).not_to receive(:new)

    expect { encoder.encode(StringIO.new(blob), width: 80) }
      .to raise_error(TerminalImage::ImageTooLarge, /PNG scanline exceeds/)
    expect { TerminalImage::KittyEncoder.prepare(StringIO.new(blob), [80, 2]) }
      .to raise_error(TerminalImage::ImageTooLarge, /PNG scanline exceeds/)
  end

  [%i[none paeth average none], %i[sub average paeth none]].each do |filters|
    context "when resizing rows filtered with #{filters.join(' ')}" do
      let(:source) { image.crop(0, 0, 15, 4) }
      let(:blob) { filtered_stream(source, filters).to_blob }
      let(:budget) { 6 * ((source.width * 4) + 1) }

      it 'rejects retained and deferred rows over budget before inflating for ANSI and Kitty' do
        stub_const('TerminalImage::BoundedPngDatastream::SCANLINE_MEMORY_BUDGET', budget - 1)
        input = StringIO.new(blob)
        expect(Zlib::Inflate).not_to receive(:new)

        expect { encoder.encode(input, width: 3) }.to raise_error(TerminalImage::ImageTooLarge, /PNG scanline exceeds/)
        expect { TerminalImage::KittyEncoder.prepare(input, [3, 1]) }
          .to raise_error(TerminalImage::ImageTooLarge, /PNG scanline exceeds/)
      end

      it 'preserves the sampled pixels at the budget for ANSI and Kitty' do
        stub_const('TerminalImage::BoundedPngDatastream::SCANLINE_MEMORY_BUDGET', budget)
        expected = source.resample_nearest_neighbor(3, 1)

        expect(encoder.encode(StringIO.new(blob), width: 3))
          .to eq(encoder.encode(StringIO.new(expected.to_blob), width: 3))
        resized = TerminalImage::KittyEncoder.prepare(StringIO.new(blob), [3, 1]) { |png| ChunkyPNG::Image.from_io(png) }
        expect(resized.pixels).to eq(expected.pixels)
      end
    end
  end

  [[1, 2, 3], [1, 1, 3], [2, 2, 4], [2, 1, 5], [4, 2, 5], [4, 1, 6]].each do |height, target_width, budget_rows|
    context "when decoding a 2 × #{height} PNG at width #{target_width}" do
      let(:source) { ChunkyPNG::Image.new(2, height, colors.first) }
      let(:blob) { source.to_blob(color_mode: ChunkyPNG::COLOR_TRUECOLOR_ALPHA, filtering: ChunkyPNG::FILTER_UP) }
      let(:stream) { TerminalImage.const_get(:BoundedPngDatastream).from_io(StringIO.new(blob)) }
      let(:budget) { budget_rows * 9 }

      it 'accepts the exact scanline budget' do
        stub_const('TerminalImage::BoundedPngDatastream::SCANLINE_MEMORY_BUDGET', budget)

        expect(TerminalImage::PngPreviewDecoder.decode(stream, target_width, height).pixels)
          .to eq(Array.new(target_width * height, colors.first))
      end

      it 'rejects a scanline one byte over budget before inflation' do
        stub_const('TerminalImage::BoundedPngDatastream::SCANLINE_MEMORY_BUDGET', budget - 1)
        expect(Zlib::Inflate).not_to receive(:new)

        expect { TerminalImage::PngPreviewDecoder.decode(stream, target_width, height) }
          .to raise_error(TerminalImage::ImageTooLarge, /PNG scanline exceeds/)
      end
    end
  end

  it 'decodes every pixel of an unscaled non-interlaced PNG with filtered rows' do
    blob = image.to_blob(color_mode: ChunkyPNG::COLOR_TRUECOLOR_ALPHA, filtering: ChunkyPNG::FILTER_UP)
    stream = TerminalImage.const_get(:BoundedPngDatastream).from_io(StringIO.new(blob))

    decoded = TerminalImage::PngPreviewDecoder.decode(stream, image.width, image.height)

    expect(decoded.pixels).to eq(image.pixels)
  end

  {
    RGBA: { color_mode: ChunkyPNG::COLOR_TRUECOLOR_ALPHA, bit_depth: 8 },
    indexed: { color_mode: ChunkyPNG::COLOR_INDEXED, bit_depth: 2 }
  }.each do |format, options|
    it "skips column sampling when reducing only the height of a non-interlaced #{format} PNG" do
      blob = image.to_blob(**options, filtering: ChunkyPNG::FILTER_UP)
      stream = TerminalImage.const_get(:BoundedPngDatastream).from_io(StringIO.new(blob))
      expected = ChunkyPNG::Image.from_blob(blob).resample_nearest_neighbor(image.width, 5)
      expect(TerminalImage.const_get(:PngSampling)).not_to receive(:indices)
      expect(TerminalImage.const_get(:PngPixelDecoder)).to receive(:build).and_wrap_original do |build, *args|
        build.call(*args).tap { |decoder| expect(decoder).not_to receive(:decode_sample) }
      end

      expect(TerminalImage::PngPreviewDecoder.decode(stream, image.width, 5).pixels).to eq(expected.pixels)
    end
  end

  def expect_reference_output(blob, width: 7, height: 5)
    resized = ChunkyPNG::Image.from_blob(blob).resample_nearest_neighbor(width, height)
    expected = encoder.encode(StringIO.new(resized.to_blob), width: width)
    expect(encoder.encode(StringIO.new(blob), width: width)).to eq(expected)
  end

  {
    rgb: { color_mode: ChunkyPNG::COLOR_TRUECOLOR, filtering: ChunkyPNG::FILTER_SUB },
    rgba: { color_mode: ChunkyPNG::COLOR_TRUECOLOR_ALPHA, filtering: ChunkyPNG::FILTER_PAETH },
    indexed: { color_mode: ChunkyPNG::COLOR_INDEXED, bit_depth: 2, filtering: ChunkyPNG::FILTER_UP },
    adam7: { color_mode: ChunkyPNG::COLOR_INDEXED, interlace: true },
    average: { color_mode: ChunkyPNG::COLOR_TRUECOLOR_ALPHA, filtering: ChunkyPNG::FILTER_AVERAGE }
  }.each do |format, options|
    it "matches full decode and resize for odd-sized #{format} PNGs" do
      expect_reference_output(image.to_blob(options))
    end
  end

  {
    RGB: { color_mode: ChunkyPNG::COLOR_TRUECOLOR, filtering: ChunkyPNG::FILTER_UP },
    RGBA: { color_mode: ChunkyPNG::COLOR_TRUECOLOR_ALPHA, filtering: ChunkyPNG::FILTER_PAETH },
    indexed: { color_mode: ChunkyPNG::COLOR_INDEXED, bit_depth: 2, filtering: ChunkyPNG::FILTER_AVERAGE }
  }.each do |format, options|
    it "matches full decoding for original and reduced odd-sized Adam7 #{format} PNGs" do
      stream = image.to_datastream(**options, interlace: true)
      if format == :RGB
        stream.transparency_chunk = ChunkyPNG::Chunk::Transparency.new('tRNS', [0, 0, 255].pack('n*'))
      end

      expect_reference_output(stream.to_blob, width: 12, height: 9)
      blob = stream.to_blob
      reference = ChunkyPNG::Image.from_blob(blob)
      expect_kitty_resize(blob, reference)
      expected = encoder.encode(StringIO.new(reference.to_blob), width: 80)
      expect(TerminalImage.const_get(:PngSampling)).not_to receive(:source_index)

      expect(encoder.encode(StringIO.new(blob), width: 80)).to eq(expected)
    end
  end

  def expect_kitty_resize(blob, reference)
    resized = TerminalImage::KittyEncoder.prepare(StringIO.new(blob), [4, 4]) { |png| ChunkyPNG::Image.from_io(png) }
    expected = reference.resample_nearest_neighbor(4, 3)

    expect(resized).to eq(expected)
  end

  {
    RGBA: { color_mode: ChunkyPNG::COLOR_TRUECOLOR_ALPHA },
    indexed: { color_mode: ChunkyPNG::COLOR_INDEXED, bit_depth: 2 }
  }.each do |format, options|
    [[15, 11], [14, 10]].each do |width, height|
      it "preserves every pixel of an unscaled #{width} × #{height} Adam7 #{format} PNG" do
        source = image.crop(0, 0, width, height)
        blob = source.to_blob(**options, interlace: true)
        stream = TerminalImage.const_get(:BoundedPngDatastream).from_io(StringIO.new(blob))

        expect(TerminalImage::PngDownsampler.new(stream, width, height).decode.pixels).to eq(source.pixels)
      end
    end
  end

  it 'decodes the exact pixel count of each one-byte row in odd-width 1-bit Adam7 passes' do
    source = ChunkyPNG::Image.new(15, 5, Array.new(75) { |index| colors[index % 2] })
    blob = source.to_blob(color_mode: ChunkyPNG::COLOR_INDEXED, bit_depth: 1, interlace: true)
    stream = TerminalImage.const_get(:BoundedPngDatastream).from_io(StringIO.new(blob))
    decoder = TerminalImage.const_get(:PngPixelDecoder).build(stream, 1)
    allow(TerminalImage.const_get(:PngPixelDecoder)).to receive(:build).and_return(decoder)
    counts = []
    allow(decoder).to receive(:decode_full_row).and_wrap_original do |decode, buffer, offset, line_size, width|
      decode.call(buffer, offset, line_size, width).tap { |row| counts << row.size if line_size == 2 }
    end

    expect(TerminalImage::PngDownsampler.new(stream, 15, 5).decode.pixels).to eq(source.pixels)
    expect(counts).to eq([2, 2, 4, 4, 4, 8, 7, 7, 7])
  end

  it 'skips empty Adam7 passes' do
    source = ChunkyPNG::Image.new(3, 1, colors.values_at(0, 2, 3))
    stream = source.to_datastream(color_mode: ChunkyPNG::COLOR_TRUECOLOR_ALPHA, interlace: true)
    red, blue, transparent = source.pixels
    data = [red, transparent, blue].map { |pixel| "\x00".b + [pixel].pack('N') }.join
    stream.data_chunks = ChunkyPNG::Chunk::ImageData.split_in_chunks(data)

    bounded_stream = TerminalImage.const_get(:BoundedPngDatastream).from_io(StringIO.new(stream.to_blob))
    expect(TerminalImage::PngDownsampler.new(bounded_stream, 3, 1).each_row.to_a).to eq([source.pixels])
    expect_reference_output(stream.to_blob, width: 2, height: 1)
  end

  [[15, 11], [7, 5]].each do |width, height|
    it "enumerates the same Adam7 rows as canvas decoding at #{width} × #{height}" do
      blob = image.to_blob(color_mode: ChunkyPNG::COLOR_TRUECOLOR_ALPHA, interlace: true)
      stream_class = TerminalImage.const_get(:BoundedPngDatastream)
      sampler = TerminalImage::PngDownsampler.new(stream_class.from_io(StringIO.new(blob)), width, height)
      canvas = TerminalImage::PngDownsampler.new(stream_class.from_io(StringIO.new(blob)), width, height).decode

      expect(sampler.each_row.to_a).to eq(canvas.pixels.each_slice(width).to_a)
    end
  end

  [false, true].each do |interlace|
    [[4, 4], [5, 3], [1, 1]].each do |width, height|
      it "matches ChunkyPNG when sampling 8 × 8 to #{width} × #{height} with interlace=#{interlace}" do
        source = ChunkyPNG::Image.new(8, 8, Array.new(64) { |index| ChunkyPNG::Color.grayscale(index) })
        blob = source.to_blob(color_mode: ChunkyPNG::COLOR_TRUECOLOR_ALPHA, interlace: interlace)
        stream = TerminalImage.const_get(:BoundedPngDatastream).from_io(StringIO.new(blob))
        sampler = TerminalImage::PngDownsampler.new(stream, width, height)

        expect(sampler.decode.pixels).to eq(source.resample_nearest_neighbor(width, height).pixels)
      end
    end
  end

  describe 'Adam7 column selection' do
    let(:columns) { TerminalImage.const_get(:PngPassColumns) }
    let(:axis) { TerminalImage.const_get(:PngPassAxis) }

    it 'covers the whole row when pass and output columns align' do
      selection = columns.samples(4096, 2048, axis.new(1, 1))

      expect(selection).to be_full_source
      expect(selection.sources.to_a).to eq((0...2048).to_a)
      expect(selection.targets.to_a).to eq((0...2048).to_a)
    end

    it 'samples final-pass source columns while covering the output row in order' do
      selection = columns.samples(120, 80, axis.new(0, 0))

      expect(selection).not_to be_full_source
      expect(selection.sources).to eq((0...120).reject { |x| x % 3 == 1 })
      expect(selection.targets).to eq(0...80)
    end

    it 'maps a contiguous subset to its output columns' do
      selection = columns.samples(10, 4, axis.new(1, 0))

      expect(selection).not_to be_full_source
      expect(selection.sources.to_a).to eq([3, 4])
      expect(selection.targets.to_a).to eq([2, 3])
    end

    it 'skips passes with no selected columns' do
      expect(columns.samples(4096, 2048, axis.new(1, 0))).to be_nil
      expect(columns.samples(10, 4, axis.new(3, 4))).to be_nil
    end
  end

  [[15, 11, 5, 7], [48, 12, 8, 8]].each do |width, height, target_width, target_height|
    it "preserves packed transparent pixels across mixed Adam7 passes at #{target_width} × #{target_height}" do
      source = ChunkyPNG::Image.new(width, height, Array.new(width * height) do |index|
        colors[((index % width) + (index / width)) % colors.size]
      end)
      blob = source.to_blob(color_mode: ChunkyPNG::COLOR_INDEXED, bit_depth: 2, interlace: true,
                            filtering: ChunkyPNG::FILTER_UP)
      stream = TerminalImage.const_get(:BoundedPngDatastream).from_io(StringIO.new(blob))
      decoder = TerminalImage::PngDownsampler.new(stream, target_width, target_height)
      allow(decoder).to receive(:pass_decoder).and_call_original
      expect(decoder).to receive(:pass_decoder)
        .with(anything, have_attributes(index: 6), anything)
        .and_wrap_original do |build, sampler, pass, pixels|
          expect(pixels).to receive(:[]=)
            .with(anything, target_width, kind_of(Array))
            .exactly(target_height / 2).times.and_call_original
          build.call(sampler, pass, pixels)
        end

      expect(decoder.decode.pixels).to eq(source.resample_nearest_neighbor(target_width, target_height).pixels)
    end
  end

  {
    packed: { color_mode: ChunkyPNG::COLOR_INDEXED, bit_depth: 2 },
    RGBA: { color_mode: ChunkyPNG::COLOR_TRUECOLOR_ALPHA }
  }.each do |format, options|
    it "samples wide Adam7 #{format} rows with aligned and irregular column spacing" do
      source = ChunkyPNG::Image.new(4096, 9, Array.new(4096 * 9) do |index|
        colors[(index ^ (index / 7) ^ (index / 4096)) % colors.size]
      end)
      blob = source.to_blob(**options, interlace: true, filtering: ChunkyPNG::FILTER_UP)
      decoded = ChunkyPNG::Image.from_blob(blob)

      sampled_positions = false
      expect(TerminalImage.const_get(:PngScanline)).to receive(:new).at_least(:once).and_wrap_original do |build, *args|
        build.call(*args).tap do |scanline|
          allow(scanline).to receive(:sample_byte_positions).and_wrap_original do |positions|
            sampled_positions = true
            positions.call
          end
        end
      end

      [2048, 1731].each do |width|
        sampled_positions = false
        stream = TerminalImage.const_get(:BoundedPngDatastream).from_io(StringIO.new(blob))
        decoder = TerminalImage::PngDownsampler.new(stream, width, 5)
        decoder_class = TerminalImage.const_get(:PngPixelDecoder)
        expect(decoder_class).to receive(:build).with(stream, anything).and_wrap_original do |build, *args|
          build.call(*args).tap { |pixels| expect(pixels).not_to receive(:decode_sample) if width == 2048 }
        end
        expect(TerminalImage.const_get(:PngSampling)).not_to receive(:indices)

        expect(decoder.decode.pixels).to eq(decoded.resample_nearest_neighbor(width, 5).pixels)
        expect(sampled_positions).to eq(width == 1731)
      end
    end
  end

  it 'samples a tall, narrow Adam7 raster without building vertical steps' do
    source = ChunkyPNG::Image.new(5, 4_097, Array.new(5 * 4_097) do |index|
      y, x = index.divmod(5)
      colors[(x ^ y ^ (y / 2)) % colors.length]
    end)
    blob = source.to_blob(interlace: true, color_mode: ChunkyPNG::COLOR_TRUECOLOR_ALPHA,
                          filtering: ChunkyPNG::FILTER_UP)
    stream = TerminalImage.const_get(:BoundedPngDatastream).from_io(StringIO.new(blob))
    expected = source.resample_nearest_neighbor(2, 2_048)
    decoder = TerminalImage::PngDownsampler.new(stream, 2, 2_048)
    expect(TerminalImage.const_get(:PngSampling)).to receive(:indices).with(5, 2).once.and_call_original

    expect(decoder.decode.pixels).to eq(expected.pixels)
  end

  [
    [1_000, false, 501],
    [1_000, true, 63],
    [1_002, true, 251]
  ].each do |size, interlace, rows|
    it "reconstructs one packed byte per Up row for a 1 × 1 preview (#{size}, interlace: #{interlace})" do
      pixels = Array.new(size * size) { |index| colors[(index ^ (index / size)) % colors.length] }
      source = ChunkyPNG::Image.new(size, size, pixels)
      blob = source.to_blob(interlace: interlace, color_mode: ChunkyPNG::COLOR_INDEXED, filtering: ChunkyPNG::FILTER_UP)
      expected = ChunkyPNG::Image.from_blob(blob).resample_nearest_neighbor(1, 1)

      expect(TerminalImage.const_get(:PngScanline)).to receive(:new).and_wrap_original do |build, *args|
        build.call(*args).tap do |scanline|
          expect(scanline).to receive(:sample_byte_positions).once.and_wrap_original do |positions|
            positions.call.tap { |bytes| expect(bytes.size).to eq(1) }
          end
          expect(scanline).not_to receive(:unfilter)
          expect(scanline).to receive(:decode_up).exactly(rows - 1).times.and_call_original
        end
      end

      stream = TerminalImage.const_get(:BoundedPngDatastream).from_io(StringIO.new(blob))
      actual = TerminalImage::PngPreviewDecoder.decode(stream, 1, 1)
      expect(actual.pixels).to eq(expected.pixels)
    end
  end

  it 'avoids per-row allocations during a continuous sparse Up run' do
    scanline = TerminalImage.const_get(:PngScanline).new(3, 1, 8, [1])
    source = "\x02\x01\x02".b * 1001
    scanline.decode(source, 0, 0, false)

    before = GC.stat(:total_allocated_objects)
    1.upto(1000) { |row| scanline.decode(source, row * 3, row, false) }
    allocated = GC.stat(:total_allocated_objects) - before

    expect(allocated).to be < 100
  end

  [1, 2, 4].each do |depth|
    pixels_per_byte = 8 / depth
    [18, 19].each do |target|
      it "samples #{target} of 20 bytes in #{depth}-bit Up rows followed by Paeth" do
        width = 20 * pixels_per_byte
        pixels = Array.new(width * 5) { |i| ChunkyPNG::Color.rgb(((i + (i / width)) % (1 << depth)) * 17, 0, 255) }
        source = ChunkyPNG::Image.new(width, 5, pixels)
        blob = filtered_stream(source, %i[none up up up paeth], mode: ChunkyPNG::COLOR_INDEXED, depth: depth).to_blob
        stream = TerminalImage.const_get(:BoundedPngDatastream).from_io(StringIO.new(blob))
        expected = ChunkyPNG::Image.from_blob(blob).resample_nearest_neighbor(target, 3)

        replay = TerminalImage.const_get(:PngUpReplay)
        if target == 18
          expect(replay).to receive(:new).once.and_call_original
        else
          expect(replay).not_to receive(:new)
        end

        expect(stream.header_chunk.depth).to eq(depth)
        expect(TerminalImage::PngPreviewDecoder.decode(stream, target, 3).pixels).to eq(expected.pixels)
      end
    end

    width = (4 * pixels_per_byte) + 1
    targets = { (2 * pixels_per_byte) + 1 => nil, 2 * pixels_per_byte => [1, 2, 3, 4], 3 => [1, 3, 4] }
    targets.each do |target, positions|
      it "samples #{depth}-bit Up rows with a partial final byte at width #{target}" do
        pixels = Array.new(width * 5) { |i| ChunkyPNG::Color.rgb((i % (1 << depth)) * 17, 0, 255) }
        source = ChunkyPNG::Image.new(width, 5, pixels)
        blob = source.to_blob(color_mode: ChunkyPNG::COLOR_INDEXED, bit_depth: depth, filtering: ChunkyPNG::FILTER_UP)
        stream = TerminalImage.const_get(:BoundedPngDatastream).from_io(StringIO.new(blob))
        expected = ChunkyPNG::Image.from_blob(blob).resample_nearest_neighbor(target, 3)

        sampling = TerminalImage.const_get(:PngSampling)
        if positions
          expect(sampling).to receive(:packed_byte_positions).once.and_wrap_original do |collect, *args|
            collect.call(*args).tap { |bytes| expect(bytes).to eq(positions) }
          end
        else
          expect(sampling).not_to receive(:packed_byte_positions)
        end

        expect(stream.header_chunk.depth).to eq(depth)
        expect(TerminalImage::PngPreviewDecoder.decode(stream, target, 3).pixels).to eq(expected.pixels)
      end
    end
  end

  it 'samples alternate RGBA pixels in a wide Up row without per-column allocations' do
    columns = TerminalImage.const_get(:PngSampling).indices(32_768, 16_384)
    row = "\x02".b + ("abcdefgh".b * columns.size)
    scanline = TerminalImage.const_get(:PngScanline).new(row.bytesize, 4, 8, columns)
    scanline.decode("\x00".b * row.bytesize, 0, 0, false)
    sampled = nil

    before = GC.stat(:total_allocated_objects)
    scanline.decode(row, 0, 1, true, final: true) { |buffer, _offset| sampled = buffer }
    allocated = GC.stat(:total_allocated_objects) - before

    expect(allocated).to be < 1_000
    expect(sampled).to eq("\x00".b + ("\x00\x00\x00\x00efgh".b * columns.size))
  end

  it 'keeps the byte-position map small for a densely sampled RGBA16 Up row' do
    columns = TerminalImage.const_get(:PngSampling).indices(1_000_000, 900_000)
    row = "\x02".b + ("abcdefgh".b * 1_000_000)
    scanline = TerminalImage.const_get(:PngScanline).new(row.bytesize, 8, 16, columns)
    scanline.decode("\x00".b + ("\x01".b * 8_000_000), 0, 0, false)

    scanline.decode(row, 0, 1, true, final: true) do |buffer, offset|
      expect(buffer.byteslice(offset + 1, 80)).to eq(("bcdefghi" * 4) + ("\x00" * 8) + ("bcdefghi" * 5))
    end
    positions = scanline.instance_variable_get(:@sample_positions)
    expect(ObjectSpace.memsize_of(positions)).to be < 1024
  end

  it 'returns the first RGBA16 Up row directly without allocating reconstruction storage' do
    columns = TerminalImage.const_get(:PngSampling).indices(1_000_000, 750_000)
    row = "\x02".b + ("abcdefgh".b * 1_000_000)
    scanline = TerminalImage.const_get(:PngScanline).new(row.bytesize, 8, 16, columns)
    expect(scanline).not_to receive(:sample_byte_positions)
    expect(TerminalImage.const_get(:PngUpReplay)).not_to receive(:new)

    expect { |block| scanline.decode(row, 0, 0, true, final: true, &block) }.to yield_with_args(equal(row), 0)
    expect(scanline.instance_variable_get(:@buffer)).to be_nil
    expect(scanline.instance_variable_get(:@sample_buffer)).to be_nil
  end

  it 'keeps column storage bounded for a ten-million-pixel single-row preview' do
    columns = TerminalImage.const_get(:PngSampling).columns(40_000_000, 10_000_000, 1)

    expect(ObjectSpace.memsize_of(columns)).to be < 1024
    expect(columns.size).to eq(10_000_000)
    expect(columns.first(3)).to eq([2, 6, 10])
  end

  {
    packed: { color_mode: ChunkyPNG::COLOR_INDEXED, bit_depth: 2 },
    rgba: { color_mode: ChunkyPNG::COLOR_TRUECOLOR_ALPHA }
  }.each do |format, options|
    it "matches single-row ANSI and Kitty previews for #{format} PNGs without caching columns" do
      source = ChunkyPNG::Image.new(15, 3, image.pixels.first(45))
      blob = source.to_blob(**options, filtering: ChunkyPNG::FILTER_UP)
      expected = ChunkyPNG::Image.from_blob(blob).resample_nearest_neighbor(5, 1)
      expect(TerminalImage.const_get(:PngSampling)).not_to receive(:indices)

      expect(encoder.encode(StringIO.new(blob), width: 5))
        .to eq(encoder.encode(StringIO.new(expected.to_blob), width: 5))
      resized = TerminalImage::KittyEncoder.prepare(StringIO.new(blob), [5, 1]) { |png| ChunkyPNG::Image.from_io(png) }
      expect(resized).to eq(expected)
    end
  end

  it 'samples a single wide Up row without creating a replay tempfile' do
    stream = image.to_datastream(color_mode: ChunkyPNG::COLOR_TRUECOLOR_ALPHA)
    stream.header_chunk.width = 2_000_000
    stream.header_chunk.height = 1
    data = "\x02".b + ([colors.first].pack('N') * stream.header_chunk.width)
    stream.data_chunks = ChunkyPNG::Chunk::ImageData.split_in_chunks(data)
    bounded = TerminalImage.const_get(:BoundedPngDatastream).from_io(StringIO.new(stream.to_blob))
    expect(Tempfile).not_to receive(:new)

    expect(TerminalImage::PngPreviewDecoder.decode(bounded, 80, 1).pixels).to eq([colors.first] * 80)
  end

  it 'keeps earlier Up rows in memory when retaining the final sample would cause a spill' do
    source = image.resample_nearest_neighbor(16_384, 5)
    blob = source.to_blob(color_mode: ChunkyPNG::COLOR_TRUECOLOR_ALPHA, filtering: ChunkyPNG::FILTER_UP)
    stream = TerminalImage.const_get(:BoundedPngDatastream).from_io(StringIO.new(blob))
    stub_const('TerminalImage::PngUpReplay::BYTE_LIMIT', 100_000)
    expect(Tempfile).not_to receive(:new)

    expect(TerminalImage::PngPreviewDecoder.decode(stream, 7, 1).pixels)
      .to eq(source.resample_nearest_neighbor(7, 1).pixels)
  end

  it 'skips Up reconstruction for the only row in each contributing Adam7 pass' do
    source = image.resample_nearest_neighbor(15, 2)
    blob = source.to_blob(color_mode: ChunkyPNG::COLOR_TRUECOLOR_ALPHA, interlace: true, filtering: ChunkyPNG::FILTER_UP)
    stream = TerminalImage.const_get(:BoundedPngDatastream).from_io(StringIO.new(blob))
    expect(TerminalImage.const_get(:PngUpReplay)).not_to receive(:new)
    expect(TerminalImage.const_get(:PngSampling)).not_to receive(:sparse_byte_positions)

    expect(TerminalImage::PngPreviewDecoder.decode(stream, 5, 2).pixels)
      .to eq(source.resample_nearest_neighbor(5, 2).pixels)
  end

  it 'decodes nearly full-width Up rows followed by Paeth without retaining or spilling them' do
    blob = filtered_stream(image, [:none] + ([:up] * (image.height - 2)) + [:paeth]).to_blob
    stream = TerminalImage.const_get(:BoundedPngDatastream).from_io(StringIO.new(blob))
    expected = ChunkyPNG::Image.from_blob(blob).resample_nearest_neighbor(14, 10)
    stub_const('TerminalImage::PngUpReplay::BYTE_LIMIT', 0)
    expect(TerminalImage.const_get(:PngUpReplay)).not_to receive(:new)
    expect(Tempfile).not_to receive(:new)

    expect(TerminalImage::PngPreviewDecoder.decode(stream, 14, 10).pixels).to eq(expected.pixels)
  end

  it 'reconstructs only sampled columns after a long Up run exceeds the replay budget' do
    source = image.resample_nearest_neighbor(4_097, 145)
    blob = source.to_blob(color_mode: ChunkyPNG::COLOR_TRUECOLOR_ALPHA, filtering: ChunkyPNG::FILTER_UP)
    expected = ChunkyPNG::Image.from_blob(blob).resample_nearest_neighbor(1, 1)

    expect(TerminalImage.const_get(:PngScanline)).to receive(:new).and_wrap_original do |build, *args|
      build.call(*args).tap do |scanline|
        expect(scanline).to receive(:sample_byte_positions).once.and_wrap_original do |positions|
          positions.call.tap { |bytes| expect(bytes.size).to eq(4) }
        end
        expect(scanline).not_to receive(:unfilter)
        expect(scanline).to receive(:decode_up).exactly(72).times.and_call_original
      end
    end

    stream = TerminalImage.const_get(:BoundedPngDatastream).from_io(StringIO.new(blob))
    expect(TerminalImage::PngPreviewDecoder.decode(stream, 1, 1).pixels).to eq(expected.pixels)
  end

  it 'closes spilled Up rows when streaming stops at the first sampled row' do
    blob = image.to_blob(color_mode: ChunkyPNG::COLOR_TRUECOLOR_ALPHA, filtering: ChunkyPNG::FILTER_UP)
    expected = ChunkyPNG::Image.from_blob(blob).resample_nearest_neighbor(7, 3)
    stream = TerminalImage.const_get(:BoundedPngDatastream).from_io(StringIO.new(blob))
    stub_const('TerminalImage::PngUpReplay::BYTE_LIMIT', 0)
    expect(Tempfile).to receive(:new).once.and_wrap_original do |create, **options|
      create.call(**options).tap { |file| expect(file).to receive(:close!).once.and_call_original }
    end

    expect(TerminalImage::PngPreviewDecoder.each_row(stream, 7, 3).first).to eq(expected.row(0))
  end

  { 'non-interlaced' => false, 'Adam7' => true }.each do |format, interlace|
    it "closes spilled Up rows when #{format} pixel decoding raises" do
      source = image.resample_nearest_neighbor(32, 32)
      blob = source.to_blob(color_mode: ChunkyPNG::COLOR_TRUECOLOR_ALPHA, interlace: interlace,
                            filtering: ChunkyPNG::FILTER_UP)
      stream = TerminalImage.const_get(:BoundedPngDatastream).from_io(StringIO.new(blob))
      decoder = TerminalImage::PngDownsampler.new(stream, 3, 32)
      stub_const('TerminalImage::PngUpReplay::BYTE_LIMIT', 0)
      expect(Tempfile).to receive(:new).once.and_wrap_original do |create, **options|
        create.call(**options).tap { |file| expect(file).to receive(:close!).once.and_call_original }
      end
      decoder_class = TerminalImage.const_get(:PngPixelDecoder)
      pixels = instance_double(decoder_class)
      allow(decoder_class).to receive(:build).and_return(pixels)
      expect(pixels).to receive(:decode_sample).once.ordered.and_return([0, 0, 0])
      expect(pixels).to receive(:decode_sample).once.ordered.and_raise(ChunkyPNG::NotSupported, 'Invalid pixel')

      expect { decoder.decode }.to raise_error(ChunkyPNG::NotSupported, 'Invalid pixel')
    end
  end

  def filtered_stream(source, filters, mode: ChunkyPNG::COLOR_TRUECOLOR_ALPHA, depth: 8)
    stream = source.to_datastream(color_mode: mode, bit_depth: depth, filtering: ChunkyPNG::FILTER_NONE)
    data = Zlib.inflate(stream.data_chunks.map(&:content).join)
    line_size = ChunkyPNG::Color.scanline_bytesize(mode, depth, source.width) + 1
    pixel_size = ChunkyPNG::Color.pixel_bytesize(mode, depth)

    filters.each_with_index.reverse_each do |filter, y|
      offset = y * line_size
      previous = y.zero? ? nil : offset - line_size
      source.send("encode_png_str_scanline_#{filter}", data, offset, previous, line_size - 1, pixel_size)
    end
    stream.data_chunks = ChunkyPNG::Chunk::ImageData.split_in_chunks(data)
    stream
  end

  describe 'scanline reconstruction through the last sampled column' do
    def reconstruction_lengths(blob, width, height)
      lengths = []
      allow(TerminalImage.const_get(:PngScanline)).to receive(:new).and_wrap_original do |build, *args|
        build.call(*args).tap do |scanline|
          allow(scanline).to receive(:decode_png_str_scanline).and_wrap_original do |decode, *params|
            lengths << params[3]
            decode.call(*params)
          end
        end
      end

      stream = TerminalImage.const_get(:BoundedPngDatastream).from_io(StringIO.new(blob))
      expected = ChunkyPNG::Image.from_blob(blob).resample_nearest_neighbor(width, height)
      expect(TerminalImage::PngDownsampler.new(stream, width, height).decode.pixels).to eq(expected.pixels)
      lengths
    end

    { sub: [14_004], average: [14_004] * 4, paeth: [14_004] * 4 }.each do |filter, lengths|
      it "limits #{filter} reconstruction to the center RGBA pixel and its predecessors" do
        source = image.resample_nearest_neighbor(7000, 7)
        blob = filtered_stream(source, [filter] * 7).to_blob

        expect(reconstruction_lengths(blob, 1, 1)).to eq(lengths)
      end
    end

    it 'includes the last packed byte in each contributing Adam7 pass' do
      source = image.resample_nearest_neighbor(65, 11)
      blob = source.to_blob(color_mode: ChunkyPNG::COLOR_INDEXED, bit_depth: 2,
                            interlace: true, filtering: ChunkyPNG::FILTER_PAETH)

      expect(reconstruction_lengths(blob, 3, 11).uniq).to eq([2, 3, 4, 7, 14])
    end

    it 'replays Up prefixes at the original source stride before Average and Paeth' do
      blob = filtered_stream(image, %i[sub up up up average up up paeth none up sub]).to_blob

      expect(reconstruction_lengths(blob, 3, 11).uniq).to eq([52])
    end
  end

  it 'samples Up rows after reconstructed even and odd predecessors' do
    # Sampling rows 1, 4, 6 and 9 reads deferred Sub rows 0 and 3, Paeth row 5 and Average row 8.
    filters = %i[sub up average sub up paeth up none average up none]
    blob = filtered_stream(image, filters).to_blob
    stream = TerminalImage.const_get(:BoundedPngDatastream).from_io(StringIO.new(blob))
    expected = ChunkyPNG::Image.from_blob(blob).resample_nearest_neighbor(7, 4)

    expect(TerminalImage::PngDownsampler.new(stream, 7, 4).decode.pixels).to eq(expected.pixels)
  end

  %i[up average paeth].each do |filter|
    it "uses the raw first Up row as the predecessor for #{filter}" do
      blob = filtered_stream(image, [:up, filter]).to_blob
      stream = TerminalImage.const_get(:BoundedPngDatastream).from_io(StringIO.new(blob))
      expected = ChunkyPNG::Image.from_blob(blob).resample_nearest_neighbor(7, 5)

      expect(TerminalImage::PngDownsampler.new(stream, 7, 5).decode.pixels).to eq(expected.pixels)
    end
  end

  %i[average paeth].each do |filter|
    it "reconstructs isolated Up rows directly before sampled #{filter} rows" do
      source = image.resample_nearest_neighbor(image.width, 10)
      blob = filtered_stream(source, [:none, filter] + ([:up, filter] * 4)).to_blob
      stream = TerminalImage.const_get(:BoundedPngDatastream).from_io(StringIO.new(blob))
      expected = ChunkyPNG::Image.from_blob(blob).resample_nearest_neighbor(7, 5)
      stub_const('TerminalImage::PngUpReplay::BYTE_LIMIT', 0)
      expect(Tempfile).not_to receive(:new)
      expect(TerminalImage.const_get(:PngUpReplay)).not_to receive(:new)

      expect(TerminalImage::PngDownsampler.new(stream, 7, 5).decode.pixels).to eq(expected.pixels)
    end

    it "discards pending Up rows and unsampled #{filter} when the next row is independent" do
      stream = filtered_stream(image, [:up, :up, filter, :none])
      data = Zlib.inflate(stream.data_chunks.map(&:content).join)
      line_size = (image.width * 4) + 1
      scanline = TerminalImage.const_get(:PngScanline).new(line_size, 4, 8, [0])
      expect(scanline).not_to receive(:unfilter)

      scanline.decode(data, 0, 0, false)
      scanline.decode(data, line_size, 1, false)
      scanline.decode(data, 2 * line_size, 2, false)
      sampled = nil
      scanline.decode(data, 3 * line_size, 3, true) do |buffer, offset|
        sampled = buffer.byteslice(offset + 1, line_size - 1)
      end
      expect(sampled).to eq(image.row(3).pack('N*'))
    ensure
      scanline&.close
    end
  end

  %i[none sub].each do |independent|
    it "skips Sub reconstruction and Up replay before independent #{independent} rows" do
      source = image.resample_nearest_neighbor(image.width, 100)
      blob = filtered_stream(source, [:none, :sub, :up, independent, :none] * 20).to_blob
      stream = TerminalImage.const_get(:BoundedPngDatastream).from_io(StringIO.new(blob))
      expected = ChunkyPNG::Image.from_blob(blob).resample_nearest_neighbor(7, 2)
      expect(TerminalImage.const_get(:PngUpReplay)).not_to receive(:new)
      expect(TerminalImage.const_get(:PngScanline)).to receive(:new).and_wrap_original do |build, *args|
        build.call(*args).tap { |scanline| expect(scanline).not_to receive(:unfilter) }
      end

      expect(TerminalImage::PngDownsampler.new(stream, 7, 2).decode.pixels).to eq(expected.pixels)
    end
  end

  %i[average paeth].product(%i[none sub]).each do |filter, independent|
    it "skips unsampled #{filter} rows followed by #{independent}" do
      blob = filtered_stream(image, ([filter, independent] * 5) + [filter]).to_blob
      stream = TerminalImage.const_get(:BoundedPngDatastream).from_io(StringIO.new(blob))
      expected = ChunkyPNG::Image.from_blob(blob).resample_nearest_neighbor(7, 5)
      expect(TerminalImage.const_get(:PngScanline)).to receive(:new).and_wrap_original do |build, *args|
        build.call(*args).tap do |scanline|
          allow(scanline).to receive(:unfilter).and_call_original
          expect(scanline).not_to receive(:unfilter).with(anything, anything, satisfy(&:even?))
        end
      end

      expect(TerminalImage::PngDownsampler.new(stream, 7, 5).decode.pixels).to eq(expected.pixels)
    end
  end

  [
    %i[sub up up none none sub up up average none none],
    %i[none average up sub paeth average paeth average paeth none sub],
    %i[sub paeth average none up up average paeth up sub none]
  ].each do |filters|
    it "resolves deferred dependencies for #{filters.join(' ')}" do
      blob = filtered_stream(image, filters).to_blob
      stream = TerminalImage.const_get(:BoundedPngDatastream).from_io(StringIO.new(blob))
      expected = ChunkyPNG::Image.from_blob(blob).resample_nearest_neighbor(7, 2)

      expect(TerminalImage::PngDownsampler.new(stream, 7, 2).decode.pixels).to eq(expected.pixels)
    end
  end

  it 'samples filter-0 rows without building the Up byte map, replay state, or reconstruction buffer' do
    blob = image.to_blob(color_mode: ChunkyPNG::COLOR_TRUECOLOR_ALPHA, filtering: ChunkyPNG::FILTER_NONE)
    stream = TerminalImage.const_get(:BoundedPngDatastream).from_io(StringIO.new(blob))
    sampler = TerminalImage::PngDownsampler.new(stream, 7, 5)
    scanline = nil
    expect(TerminalImage.const_get(:PngScanline)).to receive(:new).and_wrap_original do |build, *args|
      scanline = build.call(*args)
      expect(scanline).not_to receive(:sample_byte_positions)
      scanline
    end
    expect(TerminalImage.const_get(:PngUpReplay)).not_to receive(:new)
    expected = ChunkyPNG::Image.from_blob(blob).resample_nearest_neighbor(7, 5)

    expect(sampler.decode.pixels).to eq(expected.pixels)
    expect(scanline.instance_variable_get(:@buffer)).to be_nil
  end

  { 'before' => 1, 'after' => 10 }.each do |position, row|
    it "rejects an unknown filter on an unsampled row #{position} the sampled row" do
      stream = image.to_datastream(color_mode: ChunkyPNG::COLOR_TRUECOLOR_ALPHA, filtering: ChunkyPNG::FILTER_SUB)
      data = stream.imagedata
      data.setbyte(row * ((image.width * 4) + 1), 5)
      stream.data_chunks = ChunkyPNG::Chunk::ImageData.split_in_chunks(data)

      expect { encoder.encode(StringIO.new(stream.to_blob), width: 1) }
        .to raise_error(ChunkyPNG::NotSupported, 'Unknown filter type: 5!')
    end
  end

  it 'rejects a split scanline truncated after the last sampled row' do
    source = image.resample_nearest_neighbor(10_001, 3)
    stream = source.to_datastream(color_mode: ChunkyPNG::COLOR_TRUECOLOR_ALPHA, filtering: ChunkyPNG::FILTER_SUB)
    stream.data_chunks = ChunkyPNG::Chunk::ImageData.split_in_chunks(stream.imagedata.byteslice(0...-1))

    expect { encoder.encode(StringIO.new(stream.to_blob), width: 1) }
      .to raise_error(ChunkyPNG::ExpectationFailed, 'Invalid stream length!')
  end

  it 'emits no ANSI rows when the final scanline of a full-size Adam7 PNG is malformed' do
    stream = image.to_datastream(color_mode: ChunkyPNG::COLOR_TRUECOLOR_ALPHA, interlace: true)
    data = stream.imagedata
    data.setbyte(-((image.width * 4) + 1), 5)
    stream.data_chunks = ChunkyPNG::Chunk::ImageData.split_in_chunks(data)

    rows = []
    expect { encoder.each_row(StringIO.new(stream.to_blob), width: 80) { |row| rows << row } }
      .to raise_error(ChunkyPNG::NotSupported, 'Unknown filter type: 5!')
    expect(rows).to be_empty
  end

  it 'writes and replays spilled narrow Up rows in bounded batches including the final partial batch' do
    stub_const('TerminalImage::PngUpReplay::BYTE_LIMIT', 1300)
    replay = TerminalImage.const_get(:PngUpReplay).new(9, 13)
    writes = []
    reads = []
    batch = nil
    allow(Tempfile).to receive(:new).and_wrap_original do |create, **options|
      create.call(**options).tap do |file|
        allow(file).to receive(:write).and_wrap_original do |write, bytes|
          writes << bytes.bytesize
          write.call(bytes)
        end
        allow(file).to receive(:read).and_wrap_original do |read, size|
          reads << size
          batch = read.call(size)
        end
      end
    end

    data = (0...5000).map { |index| [2, index].pack('CQ>') }
    data.each_slice(100) do |prefixes|
      source = prefixes.map { |prefix| prefix + 'tail' }.join
      0.step(source.bytesize - 1, 13) { |offset| replay.retain(source, offset) }
    end
    rows = ''.b
    replay.each_row(5000) do |buffer, offset, _|
      expect(buffer).to equal(batch)
      rows << buffer.byteslice(offset, 9)
    end

    expect(writes).to eq([16_380, 16_380, 12_240])
    expect(reads).to eq(writes)
    expect(rows).to eq(data.join)
  ensure
    replay&.clear
  end

  %i[average paeth].product(%i[in_memory creation_failure]).each do |filter, storage|
    it "restores a deferred Sub row only once before an Up run and sampled #{filter} with #{storage} replay storage" do
      source = image.resample_nearest_neighbor(image.width, 7)
      blob = filtered_stream(source, [:sub, :up, :up, filter]).to_blob
      stream = TerminalImage.const_get(:BoundedPngDatastream).from_io(StringIO.new(blob))
      expected = ChunkyPNG::Image.from_blob(blob).resample_nearest_neighbor(7, 1)
      if storage == :creation_failure
        stub_const('TerminalImage::PngUpReplay::BYTE_LIMIT', 0)
        expect(Tempfile).to receive(:new).once.and_raise(Errno::EACCES)
      end

      expect(TerminalImage.const_get(:PngScanline)).to receive(:new).and_wrap_original do |build, *args|
        build.call(*args).tap do |scanline|
          if storage == :in_memory
            expect(scanline).to receive(:sample_up).once.and_call_original
            expect(scanline).to receive(:replay_up_rows).with(2).once.and_call_original
          end
          allow(scanline).to receive(:unfilter).and_call_original
          expect(scanline).to receive(:unfilter).with(anything, anything, 0).once.and_call_original
        end
      end

      expect(TerminalImage::PngDownsampler.new(stream, 7, 1).decode.pixels).to eq(expected.pixels)
    end
  end

  %i[in_memory spilled creation_failure first_write_failure migration_failure append_failure
     batch_failure flush_failure].each do |storage|
    it "matches full decode when Average and Paeth follow Up runs with #{storage} replay storage" do
      batched = %i[batch_failure flush_failure].include?(storage)
      source = batched ? image : image.resample_nearest_neighbor(10_001, image.height)
      stream = filtered_stream(source, %i[none up up up average up sub up paeth up up])
      line_size = (source.width * 4) + 1

      stub_const('TerminalImage::PngUpReplay::BATCH_SIZE', 2 * line_size) if batched
      byte_limit = batched || storage == :first_write_failure ? 0 : 60_000
      stub_const('TerminalImage::PngUpReplay::BYTE_LIMIT', byte_limit) unless storage == :in_memory
      case storage
      when :spilled
        scanline_class = TerminalImage.const_get(:PngScanline)
        expect(scanline_class).to receive(:new).and_wrap_original do |build, *args|
          build.call(*args).tap do |scanline|
            expect(scanline).to receive(:sample_byte_positions).once.and_call_original
            expect(scanline).to receive(:replay_up_rows).with(4).ordered.and_call_original
            expect(scanline).to receive(:replay_up_rows).with(8).ordered.and_call_original
          end
        end
      when :creation_failure
        expect(Tempfile).to receive(:new).once.and_raise(Errno::EACCES)
      when :first_write_failure, :migration_failure, :append_failure, :batch_failure, :flush_failure
        if storage == :append_failure
          expect(TerminalImage.const_get(:PngScanline)).to receive(:new).and_wrap_original do |build, *args|
            build.call(*args).tap do |scanline|
              allow(scanline).to receive(:unfilter).with(anything, anything, a_value >= 4).and_call_original
              (1..3).each do |row|
                expect(scanline).to receive(:unfilter).with(anything, anything, row).once.ordered.and_call_original
              end
            end
          end
        end
        failing_write = { append_failure: 3, flush_failure: 2 }.fetch(storage, 1)
        files = storage == :flush_failure ? 4 : 1
        failed = false
        expect(Tempfile).to receive(:new).exactly(files).times.and_wrap_original do |create, **options|
          next create.call(**options) if failed

          create.call(**options).tap do |file|
            writes = 0
            expect(file).to receive(:write).exactly(failing_write).times.and_wrap_original do |write, bytes|
              writes += 1
              next write.call(bytes) if writes < failing_write

              failed = true
              write.call(bytes.byteslice(0, 5))
              raise Errno::ENOSPC
            end
            expect(file).to receive(:close!).once.and_call_original
          end
        end
      end

      blob = stream.to_blob
      bounded_stream = TerminalImage.const_get(:BoundedPngDatastream).from_io(StringIO.new(blob))
      expected = ChunkyPNG::Image.from_blob(blob).resample_nearest_neighbor(7, 7)
      expect(TerminalImage::PngDownsampler.new(bounded_stream, 7, 7).decode.pixels).to eq(expected.pixels)
    end
  end

  it 'renders a million-pixel-wide 16-bit RGBA scanline at 80 columns' do
    stream = image.to_datastream(color_mode: ChunkyPNG::COLOR_TRUECOLOR_ALPHA)
    stream.header_chunk.width = 1_000_000
    stream.header_chunk.height = 1
    stream.header_chunk.depth = 16
    pixel = [0xffff, 0, 0, 0xffff].pack('n*')
    data = "\x00".b + (pixel * stream.header_chunk.width)
    stream.data_chunks = ChunkyPNG::Chunk::ImageData.split_in_chunks(data)

    expect(encoder.encode(StringIO.new(stream.to_blob), width: 80)).to eq("\e[38;2;255;0;0m\e[49m#{'▀' * 80}\e[0m")
  end

  it 'matches full decode and resize for Sub-filtered 16-bit RGBA PNGs' do
    stream = image.to_datastream(color_mode: ChunkyPNG::COLOR_TRUECOLOR_ALPHA)
    stream.header_chunk.depth = 16
    data = image.pixels.each_slice(image.width).map do |row|
      samples = row.pack('N*').bytes.flat_map { |byte| [byte, byte] }
      filtered = samples.each_with_index.map { |byte, index| index < 8 ? byte : (byte - samples[index - 8]) & 0xff }
      "\x01".b + filtered.pack('C*')
    end.join
    stream.data_chunks = [ChunkyPNG::Chunk::ImageData.new('IDAT', Zlib.deflate(data))]

    blob = stream.to_blob
    expect_reference_output(blob)
    expect_kitty_resize(blob, ChunkyPNG::Image.from_blob(blob))
  end

  it 'preserves RGB and grayscale color-key transparency' do
    gray = ChunkyPNG::Color.grayscale(85)
    pixels = Array.new(165) { |index| index.even? ? gray : ChunkyPNG::Color::WHITE }
    source = ChunkyPNG::Image.new(15, 11, pixels)
    [ChunkyPNG::COLOR_TRUECOLOR, ChunkyPNG::COLOR_GRAYSCALE].each do |mode|
      stream = source.to_datastream(color_mode: mode, bit_depth: mode == ChunkyPNG::COLOR_GRAYSCALE ? 2 : 8)
      key = mode == ChunkyPNG::COLOR_GRAYSCALE ? [1] : [85, 85, 85]
      stream.transparency_chunk = ChunkyPNG::Chunk::Transparency.new('tRNS', key.pack('n*'))
      expect_reference_output(stream.to_blob)
    end
  end

  def keyed_png(mode, key, opaque)
    source = ChunkyPNG::Image.new(4, 1, ChunkyPNG::Color::BLACK)
    stream = source.to_datastream(color_mode: mode)
    stream.header_chunk.depth = 16
    stream.transparency_chunk = ChunkyPNG::Chunk::Transparency.new('tRNS', key.pack('n*'))
    data = "\x00".b + (key + key + opaque + opaque).pack('n*')
    stream.data_chunks = ChunkyPNG::Chunk::ImageData.split_in_chunks(data)
    StringIO.new(stream.to_blob)
  end

  {
    grayscale: [ChunkyPNG::COLOR_GRAYSCALE, [0x1200], [0x1201], [18, 18, 18]],
    RGB: [ChunkyPNG::COLOR_TRUECOLOR, [0x1200, 0x3480, 0x56ff], [0x1200, 0x3481, 0x56ff], [18, 52, 86]]
  }.each do |format, (mode, key, opaque, rgb)|
    it "decodes full and sampled 16-bit #{format} rows at a nonzero offset without slicing" do
      stream = ChunkyPNG::Datastream.from_io(keyed_png(mode, key, opaque))
      decoder = TerminalImage.const_get(:PngPixelDecoder).build(stream, key.size * 2)
      buffer = "prefix\x00".b + (key + key + opaque).pack('n*')
      expect(buffer).not_to receive(:byteslice)

      transparent = ChunkyPNG::Color::TRANSPARENT
      visible = ChunkyPNG::Color.rgb(*rgb)
      expect(decoder.decode_full_row(buffer, 6, buffer.bytesize - 6, 3)).to eq([transparent, transparent, visible])
      expect(decoder.decode_sample(buffer, 6, [0, 2])).to eq([transparent, visible])
    end

    it "preserves the full 16-bit #{format} transparency key in an unscaled Adam7 PNG" do
      source = ChunkyPNG::Image.new(2, 1, ChunkyPNG::Color::BLACK)
      stream = source.to_datastream(color_mode: mode, interlace: true)
      stream.header_chunk.depth = 16
      stream.transparency_chunk = ChunkyPNG::Chunk::Transparency.new('tRNS', key.pack('n*'))
      scanlines = [key, opaque].map { |samples| "\x00".b + samples.pack('n*') }.join
      stream.data_chunks = ChunkyPNG::Chunk::ImageData.split_in_chunks(scanlines)

      expect(ChunkyPNG::Image).not_to receive(:from_datastream)
      expect(encoder.encode(StringIO.new(stream.to_blob), width: 2))
        .to eq("\e[49m \e[38;2;#{rgb.join(';')}m▀\e[0m")
    end

    [[4, '  ▀▀'], [2, ' ▀']].each do |width, glyphs|
      it "matches the full 16-bit #{format} transparency key at preview width #{width}" do
        expected = "\e[49m" + glyphs.sub('▀', "\e[38;2;#{rgb.join(';')}m▀") + "\e[0m"
        expect(encoder.encode(keyed_png(mode, key, opaque), width: width)).to eq(expected)
      end
    end

    it "preserves the full 16-bit #{format} transparency key when resizing for Kitty" do
      image = TerminalImage::KittyEncoder.prepare(keyed_png(mode, key, opaque), [2, 2]) do |png|
        ChunkyPNG::Image.from_io(png)
      end

      expect([image.width, image.height]).to eq([2, 1])
      expect(image.pixels).to eq([ChunkyPNG::Color::TRANSPARENT, ChunkyPNG::Color.rgb(*rgb)])
    end
  end

  [false, true].each do |interlace|
    it "handles a zlib stream split across multiple IDAT chunks (interlace: #{interlace})" do
      stream = image.to_datastream(color_mode: ChunkyPNG::COLOR_TRUECOLOR_ALPHA, interlace: interlace)
      stream.data_chunks = stream.data_chunks.first.content.bytes.each_slice(7).map do |bytes|
        ChunkyPNG::Chunk::ImageData.new('IDAT', bytes.pack('C*'))
      end

      expect_reference_output(stream.to_blob)
    end
  end

  it 'preserves the preview across an empty IDAT inside the compressed stream' do
    stream = image.to_datastream
    expected = TerminalImage.encode(StringIO.new(stream.to_blob), sixel: false, size: [3, 2])
    first, rest = stream.data_chunks.first.content.unpack('a3a*')
    stream.data_chunks = [first, ''.b, rest].map { |data| ChunkyPNG::Chunk::ImageData.new('IDAT', data) }

    expect(TerminalImage.encode(StringIO.new(stream.to_blob), sixel: false, size: [3, 2])).to eq(expected)
  end

  { 'no IDAT chunks' => [], 'only an empty IDAT' => [''.b] }.each do |description, payloads|
    [false, true].each do |interlace|
      it "rejects a PNG with #{description} before allocating preview buffers (interlace: #{interlace})" do
        stream = image.to_datastream(interlace: interlace)
        stream.data_chunks = payloads.map { |data| ChunkyPNG::Chunk::ImageData.new('IDAT', data) }
        input = StringIO.new(stream.to_blob)
        expect(TerminalImage::PngDownsampler).not_to receive(:new)

        expect { TerminalImage.encode(input, sixel: false) }.to raise_error(Zlib::BufError)
        expect { TerminalImage.show(input, sixel: false) }.to raise_error(Zlib::BufError).and output('').to_stdout
      end
    end
  end

  it 'feeds a single poorly compressible IDAT to the inflater as it is read' do
    pixels = Random.new(42).bytes(512 * 512 * 4).unpack('N*')
    source = ChunkyPNG::Image.new(512, 512, pixels)
    stream = source.to_datastream(color_mode: ChunkyPNG::COLOR_TRUECOLOR_ALPHA, filtering: ChunkyPNG::FILTER_NONE)
    compressed = stream.data_chunks.map(&:content).join
    expect(compressed.bytesize).to be > 1_000_000
    stream.data_chunks = [ChunkyPNG::Chunk::ImageData.new('IDAT', compressed)]
    input = StringIO.new(stream.to_blob)
    payload_start = input.string.index('IDAT') + 4
    payload_range = payload_start...(payload_start + compressed.bytesize)
    expected = encoder.encode(StringIO.new(source.resample_nearest_neighbor(80, 80).to_blob), width: 80)
    payload_read = 0
    inflated_input = 0

    allow(input).to receive(:read).and_wrap_original do |read, size|
      expect(size).to be <= 16_384
      payload_read += size if payload_range.cover?(input.pos)
      read.call(size)
    end
    inflater = Zlib::Inflate.new
    allow(Zlib::Inflate).to receive(:new).and_return(inflater)
    allow(inflater).to receive(:inflate).and_wrap_original do |inflate, block, &append|
      inflated_input += block.bytesize
      expect(inflated_input).to eq(payload_read)
      inflate.call(block, &append)
    end

    expect(encoder.encode(input, width: 80)).to eq(expected)
    expect(inflated_input).to eq(compressed.bytesize)
  end

  it 'validates IDAT CRCs even after the zlib stream has finished' do
    stream = image.to_datastream
    stream.data_chunks << ChunkyPNG::Chunk::ImageData.new('IDAT', ''.b)
    blob = stream.to_blob
    crc_byte = blob.rindex('IEND') - 5
    blob.setbyte(crc_byte, blob.getbyte(crc_byte) ^ 1)

    expect { encoder.encode(StringIO.new(blob), width: 7) }.to raise_error(ChunkyPNG::CRCMismatch)
  end

  it 'discards large and numerous unused chunks while decoding split indexed IDAT data with transparency' do
    stream = image.to_datastream(color_mode: ChunkyPNG::COLOR_INDEXED)
    expected = encoder.encode(StringIO.new(stream.to_blob), width: 1)
    first, rest = stream.data_chunks.first.content.unpack('a3a*')
    large_chunk = ChunkyPNG::Chunk::Generic.new('vpAg', 'a' * 50_000)
    small_chunk = ChunkyPNG::Chunk::Generic.new('vpAg', 'a')
    physical_chunk = ChunkyPNG::Chunk::Generic.new('pHYs', [1000, 2000, 1].pack('NNC'))
    chunks = [
      stream.header_chunk, stream.palette_chunk, stream.transparency_chunk, physical_chunk,
      ChunkyPNG::Chunk::ImageData.new('IDAT', first),
      ChunkyPNG::Chunk::Text.new('Title', 'Sample'),
      large_chunk,
      ChunkyPNG::Chunk::ImageData.new('IDAT', rest),
      *Array.new(1_000, small_chunk),
      stream.end_chunk
    ]
    input = StringIO.new(''.b)
    input << ChunkyPNG::Datastream::SIGNATURE
    chunks.each { |chunk| chunk.write(input) }

    allow(input).to receive(:read).and_wrap_original do |read, size|
      expect(size).to be <= 16_384
      read.call(size)
    end
    allow(ChunkyPNG::Chunk::Generic).to receive(:read).and_call_original
    expect(ChunkyPNG::Chunk::Generic).not_to receive(:read).with('vpAg', anything)
    expect(ChunkyPNG::Chunk::Physical).not_to receive(:read)

    expect(encoder.encode(input, width: 1)).to eq(expected)
  end

  it 'validates the CRC of an unused ancillary chunk' do
    chunk = [50_000, 'vpAg'].pack('Na4') + ('a' * 50_000) + [0].pack('N')
    blob = image.to_blob.insert(33, chunk)

    expect { encoder.encode(StringIO.new(blob), width: 1) }
      .to raise_error(ChunkyPNG::CRCMismatch, 'CRC mismatch for vpAg chunk')
  end

  it 'rejects an unknown critical chunk before reading its payload' do
    blob = image.to_blob.insert(33, [50_000, 'VPAg'].pack('Na4'))

    expect { encoder.encode(StringIO.new(blob), width: 1) }
      .to raise_error(ChunkyPNG::NotSupported, 'Unknown critical PNG chunk VPAg')
  end

  it 'rejects oversized decoding metadata before reading its payload' do
    blob = image.to_blob.insert(33, [50_000, 'PLTE'].pack('Na4'))

    expect { encoder.encode(StringIO.new(blob), width: 1) }
      .to raise_error(ChunkyPNG::ExpectationFailed, /PNG chunk PLTE/)
  end

  it 'rejects an Adam7 stream truncated within the unsampled final pass' do
    stream = image.crop(0, 0, 15, 9).to_datastream(interlace: true)
    data = stream.imagedata.byteslice(0...-1)
    stream.data_chunks = ChunkyPNG::Chunk::ImageData.split_in_chunks(data)

    expect { encoder.encode(StringIO.new(stream.to_blob), width: 1) }
      .to raise_error(ChunkyPNG::ExpectationFailed, 'Invalid stream length!')
  end

  it 'rejects an unknown filter in the unsampled final Adam7 pass' do
    stream = image.crop(0, 0, 15, 9).to_datastream(color_mode: ChunkyPNG::COLOR_TRUECOLOR_ALPHA, interlace: true)
    data = stream.imagedata
    data.setbyte(-((15 * 4) + 1), 5)
    stream.data_chunks = ChunkyPNG::Chunk::ImageData.split_in_chunks(data)

    expect { encoder.encode(StringIO.new(stream.to_blob), width: 1) }
      .to raise_error(ChunkyPNG::NotSupported, 'Unknown filter type: 5!')
  end

  it 'rejects an unknown filter after the last sampled row of a contributing Adam7 pass' do
    stream = image.to_datastream(color_mode: ChunkyPNG::COLOR_TRUECOLOR_ALPHA, interlace: true)
    data = stream.imagedata
    data.setbyte(-((image.width * 4) + 1), 5)
    stream.data_chunks = ChunkyPNG::Chunk::ImageData.split_in_chunks(data)
    bounded_stream = TerminalImage.const_get(:BoundedPngDatastream).from_io(StringIO.new(stream.to_blob))

    expect { TerminalImage::PngPreviewDecoder.decode(bounded_stream, 1, 1) }
      .to raise_error(ChunkyPNG::NotSupported, 'Unknown filter type: 5!')
  end

  it 'rejects excess inflated data when downsampling Adam7' do
    stream = ChunkyPNG::Image.new(2, 1, colors.first)
                             .to_datastream(color_mode: ChunkyPNG::COLOR_TRUECOLOR, interlace: true)
    stream.data_chunks = ChunkyPNG::Chunk::ImageData.split_in_chunks("\0".b * 32_768)

    expect { encoder.encode(StringIO.new(stream.to_blob), width: 1) }
      .to raise_error(TerminalImage::ImageTooLarge, 'PNG scanlines exceed 8 bytes')
  end

  it 'rejects a zlib stream with too few scanlines' do
    stream = image.to_datastream
    stream.data_chunks = [ChunkyPNG::Chunk::ImageData.new('IDAT', Zlib.deflate(''))]

    expect { encoder.encode(StringIO.new(stream.to_blob), width: 7) }
      .to raise_error(ChunkyPNG::ExpectationFailed, 'Invalid stream length!')
  end

  it 'rejects excess inflated data when downsampling' do
    stream = ChunkyPNG::Image.new(2, 1, colors.first).to_datastream(color_mode: ChunkyPNG::COLOR_TRUECOLOR)
    stream.data_chunks = ChunkyPNG::Chunk::ImageData.split_in_chunks("\0".b * 32_768)

    expect { encoder.encode(StringIO.new(stream.to_blob), width: 1) }
      .to raise_error(TerminalImage::ImageTooLarge, 'PNG scanlines exceed 7 bytes')
  end

  { 'non-interlaced Sub-filtered' => false, 'Adam7' => true }.each do |format, interlace|
    it "streams a 4000 × 4000 #{format} PNG into an 80 × 80 raster" do
      stream = ChunkyPNG::Image.new(1, 1, colors.first)
                               .to_datastream(color_mode: ChunkyPNG::COLOR_TRUECOLOR, interlace: interlace)
      stream.header_chunk.width = stream.header_chunk.height = 4_000
      passes = interlace ? ChunkyPNG::Canvas.adam7_pass_sizes(4_000, 4_000) : [[4_000, 4_000]]
      deflater = Zlib::Deflate.new
      passes.each do |width, height|
        row = if interlace
                "\x00".b + ("\xff\x00\x00".b * width)
              else
                "\x01\xff\x00\x00".b + ("\x00".b * (3 * (width - 1)))
              end
        height.times { deflater << row }
      end
      compressed = deflater.finish
      deflater.close
      midpoint = compressed.bytesize / 2
      stream.data_chunks = [compressed.byteslice(0, midpoint), compressed.byteslice(midpoint..)].map do |content|
        ChunkyPNG::Chunk::ImageData.new('IDAT', content)
      end
      input = StringIO.new(stream.to_blob)

      expect(ChunkyPNG::Chunk::ImageData).not_to receive(:combine_chunks)
      expect(ChunkyPNG::Image).not_to receive(:from_datastream)
      if interlace
        expect(ChunkyPNG::Canvas).to receive(:new).with(80, 80, Array.new(6_400, colors.first)).and_call_original
      else
        expect(ChunkyPNG::Canvas).not_to receive(:new)
        expect(TerminalImage.const_get(:PngScanline)).to receive(:new).and_wrap_original do |build, *args|
          build.call(*args).tap do |scanline|
            expect(scanline).to receive(:unfilter).exactly(80).times.and_call_original
          end
        end
      end

      lines = encoder.encode(input, width: 80).lines
      expect(lines.size).to eq(40)
      expect(lines.map { |line| line.count('▀') }).to all(eq(80))
    end
  end
end
