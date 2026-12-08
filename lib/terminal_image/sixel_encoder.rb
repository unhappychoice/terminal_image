# frozen_string_literal: true

require 'fastimage'
require 'tempfile'
require 'timeout'
require 'terminal_image/preview_size'

module TerminalImage
  module SixelEncoder
    CONVERSION_TIMEOUT = 10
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
        command = [[executable, 'img2sixel'], '-S']
        command.push('-w', dimensions[0].to_s, '-h', dimensions[1].to_s) if dimensions
        with_converter_input(file) { |input| convert(input, command, destination) }
      ensure
        file.pos = position if position
      end

      private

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
          result, status = run_converter(file, command, destination, error)
          unless status.success? && !result.nil?
            raise ConversionError,
                  "img2sixel could not convert the image (#{status}): #{File.binread(error.path).strip}"
          end

          destination ? (destination.puts unless result) : result
        end
      end

      def run_converter(file, command, destination, error)
        IO.pipe(binmode: true) do |output, writer|
          wait = Process.detach(Process.spawn(*command, in: file, out: writer, err: error))
          writer.close
          read_conversion(output, destination, wait)
        ensure
          terminate(wait) if wait&.alive?
        end
      end

      def read_conversion(output, destination, wait)
        Timeout.timeout(CONVERSION_TIMEOUT) do
          [destination ? write_sixel(output, destination) : (output.read unless output.eof?), wait.value]
        end
      rescue Timeout::Error
        raise ConversionError, "img2sixel conversion timed out after #{CONVERSION_TIMEOUT} seconds"
      end

      def terminate(wait)
        Process.kill('KILL', wait.pid)
      rescue Errno::ESRCH
        nil
      ensure
        wait.join
      end

      def write_sixel(output, destination)
        chunk = String.new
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
