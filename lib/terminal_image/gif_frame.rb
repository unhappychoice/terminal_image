# frozen_string_literal: true

require 'terminal_image/png_preview_writer'
require 'terminal_image/raster_limit'

module TerminalImage
  class GifFrame
    attr_reader :dimensions

    def initialize(dimensions)
      raise ConversionError, 'Invalid GIF canvas dimensions' unless dimensions.all?(&:positive?)

      @dimensions = dimensions
    end

    def partial?(file)
      @file = file
      file.pos = 10
      flags, background = read(3).unpack('CC')
      @palette = palette(flags)
      @background = @palette[background] || ChunkyPNG::Color::TRANSPARENT
      skip_extensions
      @left, @top, @width, @height, @flags = read(9).unpack('v4C')
      [@left, @top, @width, @height] != [0, 0, *@dimensions]
    end

    def write_canvas(output)
      raise ConversionError, 'Invalid GIF frame dimensions' unless @width.positive? && @height.positive?

      RasterLimit.check(@width, @height)
      colors = frame_palette
      rows = frame_rows
      canvas = @dimensions.last.times.lazy.map { |y| canvas_row(rows[y - @top], colors) }
      PngPreviewWriter.write_rows(output, canvas, *@dimensions)
    end

    def read(length)
      data = @file.read(length)
      raise ConversionError, 'Truncated GIF frame' unless data&.bytesize == length

      data.b
    end

    def byte = read(1).getbyte(0)

    private

    def frame_palette
      colors = @flags.anybits?(0x80) ? palette(@flags) : @palette
      colors[@transparent] = @background = ChunkyPNG::Color::TRANSPARENT if @transparent
      colors
    end

    def palette(flags)
      return [] unless flags.anybits?(0x80)

      Array.new(2 << (flags & 7)) { ChunkyPNG::Color.rgb(*read(3).bytes) }
    end

    def skip_extensions
      while (marker = byte) == 0x21
        label = byte
        while (length = byte).positive?
          data = read(length)
          @transparent = data.getbyte(3) if label == 0xf9 && data.getbyte(0).odd?
        end
      end
      raise ConversionError, 'Missing GIF frame' unless marker == 0x2c
    end

    def frame_rows
      pixels = Decoder.new(self).decode(@width * @height)
      order = 0...@height
      if @flags.anybits?(0x40)
        order = [[0, 8], [4, 8], [2, 4], [1, 2]].flat_map { |start, step| start.step(@height - 1, step).to_a }
      end
      order.each_with_index.to_h { |y, index| [y, pixels.byteslice(index * @width, @width)] }
    end

    def canvas_row(indices, colors)
      row = Array.new(@dimensions.first, @background)
      if indices && @left < row.size
        indices.byteslice(0, row.size - @left).each_byte.with_index do |index, x|
          row[@left + x] = colors.fetch(index) { raise ConversionError, 'Invalid GIF color' }
        end
      end
      row
    end

    # GIF LZW codes are packed least-significant bit first across data sub-blocks.
    class Decoder
      def initialize(frame)
        @frame = frame
        minimum = frame.byte
        raise ConversionError, 'Invalid GIF code size' unless minimum.between?(2, 8)

        @clear = 1 << minimum
        @literals = Array.new(@clear) { |index| index.chr.b } + [nil, nil]
        @bits = @count = 0
        @block = []
      end

      def decode(size)
        pixels = ''.b
        reset
        while pixels.bytesize < size
          code = next_code
          break if code == @clear + 1

          code == @clear ? reset : pixels << expand(code)
        end
        raise ConversionError, 'Invalid GIF frame size' unless pixels.bytesize == size

        pixels
      end

      private

      def reset
        @table = @literals.dup
        @width = @clear.bit_length
        @previous = nil
      end

      def expand(code)
        entry = @table[code]
        entry = @previous + @previous.byteslice(0, 1) if code == @table.size && @previous
        raise ConversionError, 'Invalid GIF code' unless entry

        add_entry(entry) if @previous && @table.size < 4096
        @previous = entry
      end

      def add_entry(entry)
        @table << (@previous + entry.byteslice(0, 1))
        @width += 1 if @width < 12 && @table.size == 1 << @width
      end

      def next_code
        while @count < @width
          @block = @frame.read(@frame.byte).bytes.reverse if @block.empty?
          raise ConversionError, 'Truncated GIF data' if @block.empty?

          @bits |= @block.pop << @count
          @count += 8
        end
        code = @bits & ((1 << @width) - 1)
        @bits >>= @width
        @count -= @width
        code
      end
    end
    private_constant :Decoder
  end
  private_constant :GifFrame
end
