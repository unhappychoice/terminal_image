# frozen_string_literal: true

require 'chunky_png'
require 'fastimage'
require 'io/console'
require 'terminal_image/bounded_png_datastream'
require 'terminal_image/png_converter'
require 'terminal_image/png_preview_decoder'
require 'terminal_image/preview_size'
require 'terminal_image/raster_limit'

module TerminalImage
  # Renders a PNG with 24-bit ANSI colors, two pixel rows per character cell.
  module AnsiEncoder
    UPPER_HALF_BLOCK = '▀'
    LOWER_HALF_BLOCK = '▄'
    DEFAULT_BACKGROUND = "\e[49m"
    RESET = "\e[0m"
    DEFAULT_WIDTH = 80
    MIN_VISIBLE_ALPHA = 128
    MAX_OUTPUT_BYTES = 10 * 1024 * 1024

    class << self
      def encode(file, width: terminal_width, height: nil)
        output = +''
        each_row(file, width: width, height: height) do |row|
          separator = output.empty? ? '' : "\n"
          if output.bytesize + separator.bytesize + row.bytesize > MAX_OUTPUT_BYTES
            raise ImageTooLarge, "ANSI output exceeds the #{MAX_OUTPUT_BYTES} byte limit"
          end

          output << separator << row
        end
        output
      end

      def each_row(file, width: terminal_width, height: nil)
        file.rewind
        stream = BoundedPngDatastream.from_io(file)
        image = decode(stream, width, height)
        (0...image.height).step(2) do |y|
          top = image.row(y)
          bottom = y + 1 < image.height ? image.row(y + 1) : []
          yield encode_line(top, bottom)
        end
      end

      def terminal_width
        [console_width, ENV.fetch('COLUMNS', nil).to_i].compact.find(&:positive?) || DEFAULT_WIDTH
      end

      private

      def decode(stream, width, height)
        header = stream.header_chunk
        fitted = PreviewSize.fit(header.width, header.height, width, height)
        PngPreviewDecoder.decode(stream, *fitted)
      end

      def console_width
        IO.console&.winsize&.last
      rescue SystemCallError
        nil
      end

      def encode_line(top, bottom)
        active_fg = active_bg = :unknown
        output = +''
        each_cell(top, bottom) do |fg, bg, glyph|
          output << color_sequence(38, fg) if fg && fg != active_fg
          output << (bg ? color_sequence(48, bg) : DEFAULT_BACKGROUND) if bg != active_bg
          active_fg = fg || active_fg
          active_bg = bg
          output << glyph
        end
        output << RESET
      end

      def each_cell(top, bottom)
        top.each_index do |x|
          upper = visible_rgb(top[x])
          lower = visible_rgb(bottom[x])
          yield upper || lower, upper && lower, cell_glyph(upper, lower)
        end
      end

      def cell_glyph(upper, lower)
        return UPPER_HALF_BLOCK if upper
        return LOWER_HALF_BLOCK if lower

        ' '
      end

      def visible_rgb(color)
        color & 0xffffff00 if color && ChunkyPNG::Color.a(color) >= MIN_VISIBLE_ALPHA
      end

      def color_sequence(code, color)
        "\e[#{code};2;#{ChunkyPNG::Color.to_truecolor_bytes(color).join(';')}m"
      end
    end
  end

  module AnsiBackend
    class << self
      def prepare(file, size)
        width, height = ansi_bounds(size)
        [png_source(file, width, height), width, height]
      end

      def encode(file, width, height)
        AnsiEncoder.encode(file, width: width, height: height)
      end

      def show(file, output, width, height)
        printed = false
        AnsiEncoder.each_row(file, width: width, height: height) do |row|
          output.puts row
          printed = true
        end
        output.puts unless printed
      end

      private

      def ansi_bounds(size)
        width = AnsiEncoder.terminal_width
        return [width, nil] unless size

        [[width, size[0]].min, size[1] * 2]
      end

      def png_source(file, width, height)
        file.rewind if file.respond_to?(:rewind)
        type = FastImage.type(file)
        return file if type == :png

        PngConverter.prepare(file, type: type, bounds: [width, height])
      end
    end
  end
end
