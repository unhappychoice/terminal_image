# frozen_string_literal: true

require 'chunky_png'
require 'fastimage'
require 'io/console'
require 'terminal_image/bounded_png_datastream'
require 'terminal_image/png_converter'
require 'terminal_image/png_preview_decoder'
require 'terminal_image/preview_size'
require 'terminal_image/raster_limit'
require 'terminal_image/renderer'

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
        RasterLimit.check(*png_dimensions(file))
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

      def png_dimensions(file)
        file.rewind
        file.read(24).to_s.b.unpack('@16N2').map(&:to_i)
      end

      def console_width
        IO.console&.winsize&.last
      rescue SystemCallError
        nil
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
        type = FastImage.type(file)
        return file if type == :png

        validate_raster(file, type)
        command, executable = image_magick_command
        raise UnsupportedFormat, unsupported_format_message(type) unless command

        PngConverter.convert(file, type: type, command: command, executable: executable, bounds: [width, height])
      end

      def validate_raster(file, type)
        unless PngConverter::DECODERS.key?(type)
          raise UnsupportedFormat, 'The ANSI fallback supports only PNG, JPEG, GIF, and WebP images'
        end

        width, height = FastImage.size(file)
        raise UnsupportedFormat, 'Could not determine image dimensions' unless width&.positive? && height&.positive?

        RasterLimit.check(width, height)
      end

      def image_magick_command
        PngConverter::COMMANDS.each do |name|
          executable = Renderer.which(name) { |candidate| PngConverter.validated_image_magick?(name, candidate) }
          return [name, executable] if executable
        end
        nil
      end

      def unsupported_format_message(type)
        "Install ImageMagick to show #{type} images without iTerm2 or libsixel"
      end
    end
  end
end
