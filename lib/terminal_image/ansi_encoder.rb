# frozen_string_literal: true

require 'chunky_png'
require 'io/console'

module TerminalImage
  # Renders a PNG with 24-bit ANSI colors, two pixel rows per character cell.
  module AnsiEncoder
    UPPER_HALF_BLOCK = '▀'
    LOWER_HALF_BLOCK = '▄'
    DEFAULT_BACKGROUND = "\e[49m"
    RESET = "\e[0m"
    DEFAULT_WIDTH = 80
    MIN_VISIBLE_ALPHA = 128
    MAX_PIXELS = 50_000_000

    class << self
      def encode(file, width: terminal_width)
        ensure_within_pixel_limit(*png_dimensions(file))
        file.rewind
        image = fit_to_width(ChunkyPNG::Image.from_io(file), width)
        encode_rows(image)
      end

      def terminal_width
        [console_width, ENV.fetch('COLUMNS', nil).to_i].compact.find(&:positive?) || DEFAULT_WIDTH
      end

      def ensure_within_pixel_limit(width, height)
        return if width.to_i * height.to_i <= MAX_PIXELS

        raise ImageTooLarge, "#{width}x#{height} exceeds the #{MAX_PIXELS} pixel limit of the ANSI fallback"
      end

      private

      def png_dimensions(file)
        file.rewind
        file.read(24).to_s.b.unpack('@16N2').map(&:to_i)
      end

      def console_width
        IO.console&.winsize&.last
      rescue SystemCallError
        nil
      end

      def fit_to_width(image, width)
        return image if image.width <= width

        height = [(image.height * width / image.width.to_f).round, 1].max
        image.resample_nearest_neighbor(width, height)
      end

      def encode_rows(image)
        output = +''
        (0...image.height).step(2) do |y|
          top = image.row(y)
          bottom = y + 1 < image.height ? image.row(y + 1) : []
          output << "\n" if y.positive?
          output << encode_line(top, bottom)
        end
        output
      end

      def encode_line(top, bottom)
        row = Row.new
        top.each_with_index { |color, x| row.append(color, bottom[x]) }
        row.finish
      end
    end

    class Row
      def initialize
        @output = +''
        @foreground = nil
        @background = :unknown
      end

      def append(top, bottom)
        upper = visible_rgb(top)
        lower = visible_rgb(bottom)
        emit_foreground(upper || lower)
        emit_background(upper && lower)
        @output << glyph(upper, lower)
      end

      def finish
        @output << RESET
      end

      private

      def emit_foreground(color)
        return if color.nil? || color == @foreground

        @output << "\e[38;2;#{rgb(color)}m"
        @foreground = color
      end

      def emit_background(color)
        return if color == @background

        @output << (color ? "\e[48;2;#{rgb(color)}m" : DEFAULT_BACKGROUND)
        @background = color
      end

      def glyph(upper, lower)
        return UPPER_HALF_BLOCK if upper
        return LOWER_HALF_BLOCK if lower

        ' '
      end

      def visible_rgb(color)
        ChunkyPNG::Color.opaque!(color) if color && ChunkyPNG::Color.a(color) >= MIN_VISIBLE_ALPHA
      end

      def rgb(color)
        ChunkyPNG::Color.to_truecolor_bytes(color).join(';')
      end
    end
    private_constant :Row
  end
end
