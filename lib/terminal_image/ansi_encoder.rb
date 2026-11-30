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
        output = +''
        each_row(file, width: width) do |row|
          output << "\n" unless output.empty?
          output << row
        end
        output
      end

      def each_row(file, width: terminal_width)
        ensure_within_pixel_limit(*png_dimensions(file))
        file.rewind
        image = fit_to_width(ChunkyPNG::Image.from_io(file), width)
        (0...image.height).step(2) do |y|
          top = image.row(y)
          bottom = y + 1 < image.height ? image.row(y + 1) : []
          yield encode_line(top, bottom)
        end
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

      def encode_line(top, bottom)
        top.each_with_index.map { |color, x| encode_cell(color, bottom[x]) }.join + RESET
      end

      def encode_cell(top, bottom)
        case [visible?(top), visible?(bottom)]
        when [true, true] then "#{foreground(top)}#{background(bottom)}#{UPPER_HALF_BLOCK}"
        when [true, false] then "#{foreground(top)}#{DEFAULT_BACKGROUND}#{UPPER_HALF_BLOCK}"
        when [false, true] then "#{foreground(bottom)}#{DEFAULT_BACKGROUND}#{LOWER_HALF_BLOCK}"
        else "#{DEFAULT_BACKGROUND} "
        end
      end

      def visible?(color)
        !color.nil? && ChunkyPNG::Color.a(color) >= MIN_VISIBLE_ALPHA
      end

      def foreground(color)
        "\e[38;2;#{rgb(color)}m"
      end

      def background(color)
        "\e[48;2;#{rgb(color)}m"
      end

      def rgb(color)
        ChunkyPNG::Color.to_truecolor_bytes(color).join(';')
      end
    end
  end
end
