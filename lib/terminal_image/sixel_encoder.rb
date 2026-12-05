# frozen_string_literal: true

require 'English'
require 'tempfile'

module TerminalImage
  module SixelEncoder
    PPM_WHITESPACE = /[ \t\r\n\v\f]/
    PPM_TOKEN_END = /[ \t\r\n\v\f#]/
    PPM_MAX_DIMENSION = (2**31) - 1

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
        command = [[executable, 'img2sixel']]
        command.push('-S', '-w', dimensions[0].to_s, '-h', dimensions[1].to_s) if dimensions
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
