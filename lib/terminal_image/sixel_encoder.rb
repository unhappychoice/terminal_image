# frozen_string_literal: true

require 'English'
require 'tempfile'

module TerminalImage
  module SixelEncoder
    class << self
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
