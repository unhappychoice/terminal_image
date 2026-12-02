# frozen_string_literal: true

require 'chunky_png'
require 'zlib'

module TerminalImage
  class PngDownsampler
    include ChunkyPNG::Canvas::PNGDecoding
    include ChunkyPNG::Canvas::Resampling

    def self.supports?(header, width)
      header.height.positive? && width.positive? && header.interlace == ChunkyPNG::INTERLACING_NONE
    end

    def initialize(stream, width, height)
      @stream = stream
      @header = stream.header_chunk
      @columns = steps(@header.width, width)
      @rows = steps(@header.height, height)
      @line_size = scanline_size(@header.width)
      @pixel_size = ChunkyPNG::Color.pixel_bytesize(@header.color, @header.depth)
      @decoder = decode_png_pixels_from_scanline_method(@header.color, @header.depth)
      @palette, @transparent_color = transparency
    end

    def decode
      pixels = []
      next_row = 0
      previous = nil
      enum_for(:each_scanline).with_index do |line, y|
        previous = unfilter(line, previous)
        next unless y == @rows[next_row]

        pixels.concat(decode_sample(previous))
        next_row += 1
      end
      ChunkyPNG::Canvas.new(@columns.size, @rows.size, pixels)
    end

    private

    def each_scanline(&block)
      buffer = ''.b
      remaining = @header.height
      each_inflated_block do |output|
        next if remaining.zero?

        remaining -= consume_scanlines(buffer << output, remaining, &block)
      end
      raise ChunkyPNG::ExpectationFailed, 'Invalid stream length!' unless remaining.zero?
    end

    def consume_scanlines(buffer, remaining)
      count = [buffer.bytesize / @line_size, remaining].min
      count.times { |index| yield buffer.byteslice(index * @line_size, @line_size) }
      buffer.slice!(0, count * @line_size)
      count
    end

    def each_inflated_block(&block)
      inflater = Zlib::Inflate.new
      @stream.data_chunks.each { |chunk| inflater.inflate(chunk.content, &block) }
      inflater.finish
    ensure
      inflater&.close
    end

    def unfilter(line, previous)
      return line if line.getbyte(0) == ChunkyPNG::FILTER_NONE

      # ChunkyPNG unfilters in place using offsets into a shared byte string.
      bytes = previous ? previous + line : line
      offset = previous ? @line_size : 0
      decode_png_str_scanline(bytes, offset, previous && 0, @line_size - 1, @pixel_size)
      bytes.byteslice(offset, @line_size)
    end

    def decode_sample(line)
      bits = @header.depth
      sample = bits < 8 ? sample_packed(line, bits) : sample_bytes(line)
      sample << ChunkyPNG::EXTRA_BYTE if @header.color == ChunkyPNG::COLOR_TRUECOLOR
      pixels = send(@decoder, sample, 0, @columns.size, @palette)
      pixels.map! { |pixel| pixel == @transparent_color ? ChunkyPNG::Color::TRANSPARENT : pixel } if @transparent_color
      pixels
    end

    def sample_bytes(line)
      @columns.each_with_object("\x00".b) do |x, sample|
        sample << line.byteslice(1 + (x * @pixel_size), @pixel_size)
      end
    end

    def sample_packed(line, bits)
      sample = "\x00".b * scanline_size(@columns.size)
      @columns.each_with_index do |column, index|
        write_packed_value(sample, index, bits, packed_value(line, column, bits))
      end
      sample
    end

    def packed_value(line, column, bits)
      source, offset = (column * bits).divmod(8)
      (line.getbyte(source + 1) >> (8 - bits - offset)) & ((1 << bits) - 1)
    end

    def write_packed_value(sample, index, bits, value)
      target, offset = (index * bits).divmod(8)
      sample.setbyte(target + 1, sample.getbyte(target + 1) | (value << (8 - bits - offset)))
    end

    def scanline_size(width)
      1 + ChunkyPNG::Color.scanline_bytesize(@header.color, @header.depth, width)
    end

    def transparency
      chunk = @stream.transparency_chunk
      case @header.color
      when ChunkyPNG::COLOR_INDEXED
        palette = ChunkyPNG::Palette.from_chunks(@stream.palette_chunk, chunk)
        raise ChunkyPNG::ExpectationFailed, 'This palette is not suitable for decoding!' unless palette.can_decode?

        [palette, nil]
      when ChunkyPNG::COLOR_TRUECOLOR then [nil, chunk&.truecolor_entry(@header.depth)]
      when ChunkyPNG::COLOR_GRAYSCALE then [nil, chunk&.grayscale_entry(@header.depth)]
      else [nil, nil]
      end
    end
  end
end
