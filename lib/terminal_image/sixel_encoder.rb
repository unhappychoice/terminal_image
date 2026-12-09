# frozen_string_literal: true

require 'English'
require 'chunky_png'
require 'fastimage'
require 'tempfile'
require 'terminal_image/preview_size'
require 'terminal_image/raster_limit'

module TerminalImage
  module SixelEncoder
    PPM_WHITESPACE = /[ \t\r\n\v\f]/
    PPM_TOKEN_END = /[ \t\r\n\v\f#]/
    PPM_MAX_DIMENSION = (2**31) - 1

    class Backend
      def initialize(executable)
        @executable = executable
      end

      def prepare(file, size)
        return [file] unless size

        bounds = PreviewSize.pixel_bounds(size)
        return unless bounds

        dimensions = image_dimensions(file)
        fitted = PreviewSize.fit(*dimensions, *bounds)
        fitted == dimensions ? [file] : [file, fitted]
      end

      def encode(file, *dimensions) = SixelEncoder.render(file, @executable, nil, *dimensions)

      def show(file, output, *dimensions) = SixelEncoder.render(file, @executable, output, *dimensions)

      private

      def image_dimensions(file)
        position = file.pos
        width, height = SixelEncoder.ppm_dimensions(file) || FastImage.size(file)
        return [width, height] if width&.positive? && height&.positive?

        raise UnsupportedFormat, 'Could not determine image dimensions'
      ensure
        file.pos = position if position
      end
    end

    class << self
      def ppm_dimensions(file)
        position = file.pos
        file.rewind
        return unless file.read(2) == 'P6' && PPM_WHITESPACE.match?(file.read(1))

        dimensions = Array.new(2) { ppm_number(file) }
        max_value = ppm_number(file)
        dimensions if dimensions.all? && (1..65_535).cover?(max_value)
      ensure
        file.pos = position
      end

      def render(file, executable, destination, dimensions = nil)
        position = file.pos
        file.rewind
        check_png_raster(file)
        file.rewind
        command = [[executable, 'img2sixel'], '-S']
        command.push('-w', dimensions[0].to_s, '-h', dimensions[1].to_s) if dimensions
        with_converter_input(file) { |input| convert(input, command, destination) }
      ensure
        file.pos = position if position
      end

      private

      def check_png_raster(file)
        header = file.read(24)
        return unless header&.bytesize == 24 && header.start_with?(ChunkyPNG::Datastream::SIGNATURE)
        return unless header.byteslice(12, 4) == 'IHDR'

        RasterLimit.check(*header.unpack('NN', offset: 16))
      end

      def ppm_number(file)
        character = ppm_token_start(file)
        value = 0
        while /[0-9]/.match?(character)
          value = (value * 10) + character.to_i
          return if value > PPM_MAX_DIMENSION

          character = file.read(1)
        end
        return unless value.positive? && PPM_TOKEN_END.match?(character)

        file.pos -= 1 if character == '#'
        value
      end

      def ppm_token_start(file)
        while (character = file.read(1))
          next if PPM_WHITESPACE.match?(character)
          return character unless character == '#'

          nil until (character = file.read(1)).nil? || character == "\n" || character == "\r"
        end
        nil
      end

      def with_converter_input(file)
        input = IO.try_convert(file)
        return yield input if input

        Tempfile.create do |buffer|
          buffer.binmode
          IO.copy_stream(file, buffer)
          buffer.rewind
          yield buffer
        end
      end

      def convert(file, command, destination)
        Tempfile.create do |error|
          result = IO.popen(command, 'rb', in: file, err: error) do |output|
            destination ? write_sixel(output, destination) : (output.read unless output.eof?)
          end
          unless (status = $CHILD_STATUS).success? && !result.nil?
            raise ConversionError,
                  "img2sixel could not convert the image (#{status}): #{File.binread(error.path).strip}"
          end

          destination ? (destination.puts unless result) : result
        end
      end

      def write_sixel(output, destination)
        chunk = String.new
        ends_with_newline = nil
        until output.eof?
          output.readpartial(16 * 1024, chunk)
          destination.write(chunk)
          destination.flush
          ends_with_newline = chunk.end_with?("\n")
        end
        ends_with_newline
      end
    end
  end
end
