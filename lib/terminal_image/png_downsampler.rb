# frozen_string_literal: true

require 'chunky_png'

module TerminalImage
  class PngDownsampler
    include ChunkyPNG::Canvas::PNGDecoding
    include ChunkyPNG::Canvas::Resampling

    def self.supports?(header, width)
      header.height.positive? && width.positive? &&
        [ChunkyPNG::INTERLACING_NONE, ChunkyPNG::INTERLACING_ADAM7].include?(header.interlace)
    end

    def initialize(stream, width, height)
      @stream = stream
      @header = stream.header_chunk
      @columns = steps(@header.width, width)
      @rows = steps(@header.height, height)
      @pixel_size = ChunkyPNG::Color.pixel_bytesize(@header.color, @header.depth)
      @decoder = decode_png_pixels_from_scanline_method(@header.color, @header.depth)
      @palette, @transparent_color = transparency
    end

    def decode
      pixels = Array.new(@columns.size * @rows.size)
      decode_line = nil
      @stream.each_scanline do |pass, line, y|
        decode_line = pass_decoder(pass, pixels) if y.zero?
        decode_line.call(line, y)
      end
      ChunkyPNG::Canvas.new(@columns.size, @rows.size, pixels)
    end

    private

    def pass_decoder(pass, pixels)
      x_shift, x_offset, y_shift, y_offset = pass_offsets(pass)
      columns = pass_samples(@columns, x_shift, x_offset).transpose
      target_row = 0
      previous = nil
      lambda do |line, y|
        previous = unfilter(line, previous)
        source_row = (y << y_shift) + y_offset
        target_row += 1 while @rows.fetch(target_row, @header.height) < source_row
        write_row(pixels, target_row, previous, columns) if @rows[target_row] == source_row
      end
    end

    def pass_offsets(pass)
      return [0, 0, 0, 0] if @header.interlace == ChunkyPNG::INTERLACING_NONE

      ChunkyPNG::Canvas.adam7_multiplier_offset(pass)
    end

    def write_row(pixels, row, line, columns)
      source, target = columns
      return unless source

      sample = decode_sample(line, source)
      start = row * @columns.size
      target.each_with_index { |x, index| pixels[start + x] = sample[index] }
    end

    def pass_samples(samples, shift, offset)
      mask = (1 << shift) - 1
      samples.filter_map.with_index { |source, target| [source >> shift, target] if (source & mask) == offset }
    end

    def unfilter(line, previous)
      return line if line.getbyte(0) == ChunkyPNG::FILTER_NONE

      # ChunkyPNG unfilters in place using offsets into a shared byte string.
      line_size = line.bytesize
      bytes = previous ? previous + line : line
      offset = previous ? line_size : 0
      decode_png_str_scanline(bytes, offset, previous && 0, line_size - 1, @pixel_size)
      bytes.byteslice(offset, line_size)
    end

    def decode_sample(line, columns)
      bits = @header.depth
      sample = bits < 8 ? sample_packed(line, bits, columns) : sample_bytes(line, columns)
      sample << ChunkyPNG::EXTRA_BYTE if @header.color == ChunkyPNG::COLOR_TRUECOLOR
      pixels = send(@decoder, sample, 0, columns.size, @palette)
      pixels.map! { |pixel| pixel == @transparent_color ? ChunkyPNG::Color::TRANSPARENT : pixel } if @transparent_color
      pixels
    end

    def sample_bytes(line, columns)
      columns.each_with_object("\x00".b) do |x, sample|
        sample << line.byteslice(1 + (x * @pixel_size), @pixel_size)
      end
    end

    def sample_packed(line, bits, columns)
      sample = "\x00".b * (1 + ChunkyPNG::Color.scanline_bytesize(@header.color, bits, columns.size))
      columns.each_with_index do |column, index|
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
