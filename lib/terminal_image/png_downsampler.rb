# frozen_string_literal: true

require 'chunky_png'

module TerminalImage
  class PngDownsampler
    include ChunkyPNG::Canvas::Resampling

    def self.supports?(header, width)
      header.height.positive? && width.positive? &&
        [ChunkyPNG::INTERLACING_NONE, ChunkyPNG::INTERLACING_ADAM7].include?(header.interlace)
    end

    def initialize(stream, width, height)
      @stream = stream
      @header = stream.header_chunk
      @width = width
      @height = height
      @unscaled = width == @header.width && height == @header.height
      @pixel_size = ChunkyPNG::Color.pixel_bytesize(@header.color, @header.depth)
      @keyed_decoder = PngTransparencyKey16.read(stream)
      return if @unscaled && @header.interlace == ChunkyPNG::INTERLACING_NONE

      @pixel_decoder = PngPixelDecoder.new(stream, @pixel_size) unless @keyed_decoder
    end

    def decode
      pixels = @header.interlace == ChunkyPNG::INTERLACING_NONE ? each_row.flat_map(&:itself) : decode_adam7
      ChunkyPNG::Canvas.new(@width, @height, pixels)
    end

    def each_row(&emit)
      return enum_for(__method__) unless emit

      columns = steps(@header.width, @width) unless @unscaled
      PngRowSampler.new(@stream, @height, @pixel_size).each_row do |buffer, offset, line_size|
        @pixel_decoder ||= PngPixelDecoder.new(@stream, @pixel_size) unless @keyed_decoder
        row = columns ? sample_row_pixels(buffer, offset, columns) : full_row(buffer, offset, line_size, @width)
        emit.call(row)
      end
    end

    private

    def decode_adam7
      @columns = steps(@header.width, @width) unless @unscaled
      pixels = Array.new(@width * @height)
      decode_line = nil
      @stream.each_scanline do |pass, source, source_offset, line_size, y|
        decode_line = pass_decoder(pass, pixels, line_size) if y.zero?
        decode_line.call(source, source_offset, y)
      end
      pixels
    end

    def pass_decoder(pass, pixels, line_size)
      offsets = ChunkyPNG::Canvas.adam7_multiplier_offset(pass)
      return decode_full_pass(pixels, offsets, line_size) if @unscaled

      columns = pass_samples(@columns, *offsets.first(2))
      return PngScanline.method(:validate_filter) if columns.empty?

      decode_pass(pixels, columns.transpose, offsets.last(2), line_size)
    end

    def decode_full_pass(pixels, offsets, line_size)
      scanline = PngScanline.new(line_size, @pixel_size)
      x_shift, x_offset = offsets
      width = ((@width - 1 - x_offset) >> x_shift) + 1
      lambda do |source, source_offset, y|
        scanline.decode(source, source_offset, y, true) do |buffer, offset|
          row = full_row(buffer, offset, line_size, width)
          write_pass_row(pixels, row, y, offsets)
        end
      end
    end

    def write_pass_row(pixels, row, pass_row, (x_shift, x_offset, y_shift, y_offset))
      start = (((pass_row << y_shift) + y_offset) * @width) + x_offset
      row.each_with_index { |pixel, x| pixels[start + (x << x_shift)] = pixel }
    end

    def full_row(buffer, offset, line_size, width)
      return @keyed_decoder.decode_row(buffer, offset, 0...width) if @keyed_decoder

      @pixel_decoder.decode_full_row(buffer, offset, line_size, width)
    end

    def decode_pass(pixels, columns, offsets, line_size)
      rows = PngPassRows.new(@header.height, @height, offsets)
      return PngScanline.method(:validate_filter) unless rows.pass_row

      scanline = PngScanline.new(line_size, @pixel_size)
      lambda do |source, source_offset, y|
        next PngScanline.validate_filter(source, source_offset, y) unless rows.pass_row

        scanline.decode(source, source_offset, y, y == rows.pass_row) do |data, offset|
          write_row(pixels, rows.target, data, offset, columns)
          rows.advance
        end
      end
    end

    def write_row(pixels, row, buffer, offset, (source, target))
      sample = sample_row_pixels(buffer, offset, source)
      target.each_with_index { |x, index| pixels[(row * @width) + x] = sample[index] }
    end

    def sample_row_pixels(buffer, offset, columns)
      return @keyed_decoder.decode_row(buffer, offset, columns) if @keyed_decoder

      @pixel_decoder.decode_sample(buffer, offset, columns)
    end

    def pass_samples(samples, shift, offset)
      mask = (1 << shift) - 1
      samples.filter_map.with_index { |source, target| [source >> shift, target] if (source & mask) == offset }
    end
  end

  class PngRowSampler
    def initialize(stream, height, pixel_size)
      @stream = stream
      @source_height = stream.header_chunk.height
      @height = height
      @pixel_size = pixel_size
    end

    def each_row
      target = 0
      scanline = nil
      @stream.each_scanline do |_, source, offset, line_size, y|
        next PngScanline.validate_filter(source, offset, y) if target == @height

        scanline ||= PngScanline.new(line_size, @pixel_size)
        scanline.decode(source, offset, y, y == sample_row(target)) do |data, start|
          yield data, start, line_size
          target += 1
        end
      end
    end

    private

    def sample_row(target)
      # Match ChunkyPNG's nearest-neighbor sampling at the center of each output pixel.
      (((2 * target) + 1) * @source_height) / (2 * @height)
    end
  end

  class PngPassRows
    attr_reader :target, :pass_row

    def initialize(source_height, target_height, (shift, offset))
      @source_height = source_height
      @target_height = target_height
      @shift = shift
      @offset = offset
      @mask = (1 << shift) - 1
      @target = -1
      advance
    end

    def advance
      @target += 1
      @target += 1 while @target < @target_height && (source_row & @mask) != @offset
      @pass_row = @target < @target_height ? source_row >> @shift : nil
    end

    private

    def source_row
      # Match ChunkyPNG's nearest-neighbor steps at the center of each target row.
      (((2 * @target) + 1) * @source_height) / (2 * @target_height)
    end
  end

  class PngPixelDecoder
    include ChunkyPNG::Canvas::PNGDecoding

    def initialize(stream, pixel_size)
      @header = stream.header_chunk
      @pixel_size = pixel_size
      @decoder = decode_png_pixels_from_scanline_method(@header.color, @header.depth)
      @rgb8 = @header.color == ChunkyPNG::COLOR_TRUECOLOR && @header.depth == 8
      @palette, @transparent_color = transparency(stream)
    end

    def decode_full_row(buffer, offset, line_size, width)
      # ChunkyPNG's RGB8 decoder reads a fourth byte after each RGB triple.
      if @rgb8 && offset + line_size == buffer.bytesize
        buffer = buffer.byteslice(offset, line_size) << ChunkyPNG::EXTRA_BYTE
        offset = 0
      end
      decode_row_pixels(buffer, offset, width)
    end

    def decode_sample(buffer, offset, columns)
      bits = @header.depth
      sample = bits < 8 ? sample_packed(buffer, offset, bits, columns) : sample_bytes(buffer, offset, columns)
      sample << ChunkyPNG::EXTRA_BYTE if @header.color == ChunkyPNG::COLOR_TRUECOLOR
      decode_row_pixels(sample, 0, columns.size)
    end

    private

    def decode_row_pixels(buffer, offset, width)
      pixels = send(@decoder, buffer, offset, width, @palette)
      pixels.map! { |pixel| pixel == @transparent_color ? ChunkyPNG::Color::TRANSPARENT : pixel } if @transparent_color
      pixels
    end

    def sample_bytes(buffer, offset, columns)
      columns.each_with_object("\x00".b) do |x, sample|
        sample << buffer.byteslice(offset + 1 + (x * @pixel_size), @pixel_size)
      end
    end

    def sample_packed(buffer, offset, bits, columns)
      sample = "\x00".b * (1 + ChunkyPNG::Color.scanline_bytesize(@header.color, bits, columns.size))
      columns.each_with_index do |column, index|
        write_packed_value(sample, index, bits, packed_value(buffer, offset, column, bits))
      end
      sample
    end

    def packed_value(buffer, offset, column, bits)
      source, bit_offset = (column * bits).divmod(8)
      (buffer.getbyte(offset + source + 1) >> (8 - bits - bit_offset)) & ((1 << bits) - 1)
    end

    def write_packed_value(sample, index, bits, value)
      target, offset = (index * bits).divmod(8)
      sample.setbyte(target + 1, sample.getbyte(target + 1) | (value << (8 - bits - offset)))
    end

    def transparency(stream)
      chunk = stream.transparency_chunk
      case @header.color
      when ChunkyPNG::COLOR_INDEXED
        palette = ChunkyPNG::Palette.from_chunks(stream.palette_chunk, chunk)
        raise ChunkyPNG::ExpectationFailed, 'This palette is not suitable for decoding!' unless palette.can_decode?

        [palette, nil]
      when ChunkyPNG::COLOR_TRUECOLOR then [nil, chunk&.truecolor_entry(@header.depth)]
      when ChunkyPNG::COLOR_GRAYSCALE then [nil, chunk&.grayscale_entry(@header.depth)]
      else [nil, nil]
      end
    end
  end

  class PngScanline
    include ChunkyPNG::Canvas::PNGDecoding

    def self.validate_filter(source, source_offset, _row)
      filter = source.getbyte(source_offset)

      raise ChunkyPNG::NotSupported, "Unknown filter type: #{filter}!" if filter > ChunkyPNG::FILTER_PAETH
    end

    def initialize(line_size, pixel_size)
      @line_size = line_size
      @pixel_size = pixel_size
    end

    def decode(source, source_offset, row, sampled)
      filter = source.getbyte(source_offset)
      if filter.zero? || (filter == ChunkyPNG::FILTER_SUB && !sampled)
        @previous_source = source
        @previous_offset = source_offset
        yield source, source_offset if sampled
        return
      end

      offset = reconstruct(source, source_offset, row, filter)
      yield @buffer, offset if sampled
    end

    private

    def reconstruct(source, source_offset, row, filter)
      @buffer ||= "\x00".b * (2 * @line_size)
      restore_previous_row(row) if @previous_source && filter > ChunkyPNG::FILTER_SUB
      @previous_source = nil
      unfilter(source, source_offset, row)
    end

    def restore_previous_row(row)
      unless @previous_source.getbyte(@previous_offset).zero?
        return unfilter(@previous_source, @previous_offset, row - 1)
      end

      offset = row.even? ? @line_size : 0
      @buffer.bytesplice(offset, @line_size, @previous_source, @previous_offset, @line_size)
    end

    def unfilter(source, source_offset, row)
      # Alternate slots so ChunkyPNG can read the previous row in place.
      offset = row.even? ? 0 : @line_size
      @buffer.bytesplice(offset, @line_size, source, source_offset, @line_size)
      decode_png_str_scanline(@buffer, offset, row.zero? ? nil : @line_size - offset, @line_size - 1, @pixel_size)
      offset
    end
  end

  class PngTransparencyKey16
    def self.read(stream)
      header = stream.header_chunk
      return unless header.depth == 16 && stream.transparency_chunk
      return unless [ChunkyPNG::COLOR_GRAYSCALE, ChunkyPNG::COLOR_TRUECOLOR].include?(header.color)

      new(stream.transparency_chunk.content, ChunkyPNG::Color.pixel_bytesize(header.color, header.depth))
    end

    def initialize(key, pixel_size)
      @key = key
      @pixel_size = pixel_size
    end

    def decode_row(buffer, offset, columns)
      columns.map { |x| decode_pixel(buffer, offset + 1 + (x * @pixel_size)) }
    end

    private

    def decode_pixel(buffer, offset)
      return ChunkyPNG::Color::TRANSPARENT if buffer.byteslice(offset, @pixel_size) == @key

      red = buffer.getbyte(offset)
      return ChunkyPNG::Color.grayscale(red) if @pixel_size == 2

      ChunkyPNG::Color.rgb(red, buffer.getbyte(offset + 2), buffer.getbyte(offset + 4))
    end
  end

  private_constant :PngRowSampler, :PngPassRows, :PngPixelDecoder, :PngScanline, :PngTransparencyKey16
end
