# frozen_string_literal: true

require 'English'
require 'tempfile'

module TerminalImage
  module SixelEncoder
    class << self
      def render(file, executable, destination)
        position = file.pos
        file.rewind
        convert(file, executable, destination)
      ensure
        file.pos = position if position
      end

      private

      def convert(file, executable, destination)
        Tempfile.create do |error|
          result = IO.popen([[executable, 'img2sixel']], 'rb', in: file, err: error) do |output|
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
