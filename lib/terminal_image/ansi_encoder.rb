# frozen_string_literal: true

require 'chunky_png'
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
    CHANNEL_VALUES = Array.new(256) { |value| value.to_s.freeze }.freeze
    private_constant :CHANNEL_VALUES
    RESET = "\e[0m"
    DEFAULT_WIDTH = 80
    MIN_VISIBLE_ALPHA = 128
    MAX_OUTPUT_BYTES = 10 * 1024 * 1024

    class << self
      def encode(file, width: terminal_width, height: nil)
        output = +''
        each_row_pair(file, width, height, max_bytes: MAX_OUTPUT_BYTES) do |top, bottom|
          separator = output.empty? ? '' : "\n"
          remaining = MAX_OUTPUT_BYTES - output.bytesize - separator.bytesize
          output << separator << encode_line(top, bottom, remaining)
        end
        output
      end

      def each_row(file, width: terminal_width, height: nil)
        each_row_pair(file, width, height) { |top, bottom| yield encode_line(top, bottom) }
      end

      def terminal_width
        [console_width, environment_width].compact.find(&:positive?) || DEFAULT_WIDTH
      end

      private

      def environment_width
        columns = ENV.fetch('COLUMNS', nil).to_s.b
        columns.to_i if columns.match?(/\A\d+\z/)
      end

      def console_width
        IO.console&.winsize&.last
      rescue IOError, SystemCallError, NotImplementedError
        nil
      end

      def each_row_pair(file, width, height, max_bytes: nil)
        file.rewind
        stream = BoundedPngDatastream.from_io(file)
        header = stream.header_chunk
        fitted = PreviewSize.fit(header.width, header.height, width, height)
        consume_bytes(max_bytes, minimum_output_bytes(*fitted)) if max_bytes

        PngPreviewDecoder.each_row(stream, *fitted).each_slice(2) do |top, bottom|
          yield top, bottom || []
        end
      end

      def minimum_output_bytes(width, height)
        rows = (height + 1) / 2
        blank_row_bytes = DEFAULT_BACKGROUND.bytesize + width + RESET.bytesize
        (rows * blank_row_bytes) + (rows - 1)
      end

      def encode_line(top, bottom, remaining = nil)
        output = +''
        remaining = consume_bytes(remaining, RESET.bytesize) if remaining
        each_styled_cell(top, bottom) do |foreground, background, glyph|
          remaining = consume_bytes(remaining, foreground.bytesize + background.bytesize + glyph.bytesize) if remaining
          output << foreground << background << glyph
        end
        output << RESET
      end

      def consume_bytes(remaining, bytes)
        raise ImageTooLarge, "ANSI output exceeds the #{MAX_OUTPUT_BYTES} byte limit" if bytes > remaining

        remaining - bytes
      end

      def each_styled_cell(top, bottom)
        active_fg = active_bg = :unknown
        each_cell(top, bottom) do |fg, bg, glyph|
          foreground = fg && fg != active_fg ? color_sequence('38', fg) : ''
          background = bg == active_bg ? '' : background_sequence(bg)
          yield foreground, background, glyph
          active_fg = fg || active_fg
          active_bg = bg
        end
      end

      def background_sequence(color)
        color ? color_sequence('48', color) : DEFAULT_BACKGROUND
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
        red = CHANNEL_VALUES[ChunkyPNG::Color.r(color)]
        green = CHANNEL_VALUES[ChunkyPNG::Color.g(color)]
        blue = CHANNEL_VALUES[ChunkyPNG::Color.b(color)]
        "\e[#{code};2;#{red};#{green};#{blue}m"
      end
    end
  end

  module AnsiBackend
    class << self
      def prepare(file, size, type:)
        width, height = ansi_bounds(size)
        return yield file, width, height if type == :png

        PngConverter.prepare(file, type: type, bounds: [width, height]) { |png| yield png, width, height }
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
    end
  end
end
