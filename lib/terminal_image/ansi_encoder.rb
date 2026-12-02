# frozen_string_literal: true

require 'chunky_png'
require 'io/console'
require 'stringio'
require 'terminal_image/png_downsampler'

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
    PNG_TEXT_CHUNKS = %w[tEXt zTXt iTXt].freeze

    class << self
      def encode(file, width: terminal_width)
        ensure_within_pixel_limit(*png_dimensions(file))
        stream = ChunkyPNG::Datastream.from_io(png_without_text(file))
        ensure_within_pixel_limit(stream.header_chunk.width, stream.header_chunk.height)
        encode_rows(decode(stream, width))
      end

      def terminal_width
        [console_width, ENV.fetch('COLUMNS', nil).to_i].compact.find(&:positive?) || DEFAULT_WIDTH
      end

      def ensure_within_pixel_limit(width, height)
        return if width.to_i * height.to_i <= MAX_PIXELS

        raise ImageTooLarge, "#{width}x#{height} exceeds the #{MAX_PIXELS} pixel limit of the ANSI fallback"
      end

      private

      def decode(stream, width)
        header = stream.header_chunk
        return ChunkyPNG::Canvas.from_datastream(stream) if header.width <= width

        height = [(header.height * width / header.width.to_f).round, 1].max
        return PngDownsampler.new(stream, width, height).decode if downsample_scanlines?(header, width)

        ChunkyPNG::Canvas.from_datastream(stream).resample_nearest_neighbor!(width, height)
      end

      def downsample_scanlines?(header, width)
        header.height.positive? && width.positive? && header.interlace == ChunkyPNG::INTERLACING_NONE
      end

      def png_without_text(file)
        file.rewind
        file.set_encoding(Encoding::BINARY)
        ChunkyPNG::Datastream.verify_signature!(file)
        png = StringIO.new(''.b)
        png.write(ChunkyPNG::Datastream::SIGNATURE)
        copy_png_chunks(file, png)
        png.rewind
        png
      end

      def copy_png_chunks(file, png)
        loop do
          header = ChunkyPNG::Chunk.read_bytes(file, 8)
          length, type = header.unpack('Na4')
          copy_png_chunk(file, png, header, length + 4, type)
          break if type == 'IEND'
        end
      end

      def copy_png_chunk(file, png, header, size, type)
        return file.seek(size, IO::SEEK_CUR) if PNG_TEXT_CHUNKS.include?(type)

        png.write(header)
        return if IO.copy_stream(file, png, size) == size

        raise ChunkyPNG::ExpectationFailed, "Couldn't read #{size} bytes from PNG chunk #{type}."
      end

      def png_dimensions(file)
        file.rewind
        file.read(24).to_s.b.unpack('@16N2').map(&:to_i)
      end

      def console_width
        IO.console&.winsize&.last
      rescue SystemCallError
        nil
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
        active_fg = nil
        active_bg = :unknown
        top.each_index.with_object(+'') do |x, output|
          fg, bg, glyph = cell_attributes(top[x], bottom[x])
          output << color_sequence(38, fg) if fg && fg != active_fg
          output << (bg ? color_sequence(48, bg) : DEFAULT_BACKGROUND) if bg != active_bg
          active_fg = fg || active_fg
          active_bg = bg
          output << glyph
        end << RESET
      end

      def cell_attributes(top, bottom)
        top = visible_rgb(top)
        bottom = visible_rgb(bottom)
        return [top, bottom, UPPER_HALF_BLOCK] if top
        return [bottom, nil, LOWER_HALF_BLOCK] if bottom

        [nil, nil, ' ']
      end

      def visible_rgb(color)
        color & 0xffffff00 if color && ChunkyPNG::Color.a(color) >= MIN_VISIBLE_ALPHA
      end

      def color_sequence(code, color)
        "\e[#{code};2;#{ChunkyPNG::Color.to_truecolor_bytes(color).join(';')}m"
      end
    end
  end
end
