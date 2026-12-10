# frozen_string_literal: true

require 'fastimage'
require 'strscan'
require 'tempfile'
require 'timeout'
require 'terminal_image/preview_size'

module TerminalImage
  module SixelEncoder
    CONVERSION_TIMEOUT = 10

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
        PPMHeader.new(file).dimensions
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

    class PPMHeader
      BLOCK_SIZE = 4096
      WHITESPACE = /[ \t\r\n\v\f]+/
      TOKEN_END = /[ \t\r\n\v\f#]/
      MAX_DIMENSION = (2**31) - 1

      def initialize(file)
        @file = file
        @buffer = StringScanner.new(''.b)
      end

      def dimensions
        return unless buffered? && @buffer.skip(/P6[ \t\r\n\v\f]/)

        dimensions = Array.new(2) { number }
        return unless dimensions.all? && (1..65_535).cover?(number)

        dimensions
      end

      private

      def number
        skip_separators
        value = 0
        while buffered? && (digit = @buffer.scan(/[0-9]/))
          value = (value * 10) + digit.to_i
          return if value > MAX_DIMENSION
        end
        value if value.positive? && @buffer.match?(TOKEN_END)
      end

      def skip_separators
        while buffered?
          if @buffer.skip(WHITESPACE)
            next
          elsif @buffer.skip(/#/)
            skip_comment
          else
            break
          end
        end
      end

      def skip_comment
        while buffered?
          return if @buffer.skip_until(/[\r\n]/)

          @buffer.terminate
        end
      end

      def buffered?
        return true unless @buffer.eos?

        block = @file.read(BLOCK_SIZE)
        return false if block.nil? || block.empty?

        @buffer.string = block.b
        true
      end
    end
    private_constant :PPMHeader
  end
end
