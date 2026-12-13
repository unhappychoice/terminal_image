# frozen_string_literal: true

require 'fastimage'
require 'strscan'
require 'tempfile'
require 'timeout'
require 'terminal_image/preview_size'
require 'terminal_image/raster_limit'

module TerminalImage
  module SixelEncoder
    CONVERSION_TIMEOUT = 10
    class DeadlineExceeded < Timeout::Error; end
    private_constant :DeadlineExceeded

    class Backend
      def initialize(executable)
        @executable = executable
      end

      def prepare(file, size)
        return [file] unless size

        bounds = PreviewSize.pixel_bounds(size)
        return unless bounds

        [file, bounds]
      end

      def encode(file, bounds = nil)
        return SixelEncoder.render(file, @executable, nil) unless bounds

        SixelEncoder.render(file, @executable, nil) { |header| fitted_dimensions(file, bounds, header) }
      end

      def show(file, output, bounds = nil)
        return SixelEncoder.render(file, @executable, output) unless bounds

        SixelEncoder.render(file, @executable, output) { |header| fitted_dimensions(file, bounds, header) }
      end

      private

      def fitted_dimensions(file, bounds, header)
        dimensions = header ? header.dimensions : image_dimensions(file)
        fitted = PreviewSize.fit(*dimensions, *bounds)
        fitted unless fitted == dimensions
      end

      def image_dimensions(file)
        position = file.pos
        width, height = raster_dimensions(file)
        return [width, height] if width&.positive? && height&.positive?

        raise UnsupportedFormat, 'Could not determine image dimensions'
      ensure
        file.pos = position if position
      end

      def raster_dimensions(file)
        file.rewind
        image = FastImage.new(file)
        dimensions = image.size
        # img2sixel renders JPEGs in stored raster order.
        return dimensions.reverse if dimensions && image.type == :jpeg && image.orientation >= 5

        dimensions
      end
    end

    module ConversionTempfile
      private

      def with_conversion_tempfile
        Thread.handle_interrupt(DeadlineExceeded => :never) do
          Tempfile.create do |file|
            Thread.handle_interrupt(DeadlineExceeded => :immediate) { yield file }
          end
        end
      end
    end
    private_constant :ConversionTempfile
    extend ConversionTempfile

    class << self
      def pnm_dimensions(file) = PNMHeader.read(file)&.dimensions

      def ppm_dimensions(file) = PNMHeader.read(file, PNMHeader::BINARY_PPM_MAGIC)&.dimensions

      def render(file, executable, destination, dimensions = nil)
        position = file.pos
        with_conversion_deadline do
          header = PNMHeader.read(file, block_given? ? PNMHeader::MAGIC : PNMHeader::BINARY_PPM_MAGIC)
          check_gif_canvas(file) unless header
          dimensions = yield(header) if block_given?
          command = converter_command(executable, dimensions)
          with_converter_input(file, header) { |input| Converter.run(input, command, destination) }
        end
      ensure
        file.pos = position if position
      end

      private

      def converter_command(executable, dimensions)
        command = [[executable, 'img2sixel'], '-S']
        command.push('-w', dimensions[0].to_s, '-h', dimensions[1].to_s) if dimensions
        command
      end

      def with_conversion_deadline(&)
        Timeout.timeout(CONVERSION_TIMEOUT, DeadlineExceeded, &)
      rescue DeadlineExceeded
        raise ConversionError, "img2sixel conversion timed out after #{CONVERSION_TIMEOUT} seconds"
      end

      def check_gif_canvas(file)
        file.rewind
        header = file.read(10)&.b
        return unless header&.bytesize == 10 && header.start_with?('GIF87a', 'GIF89a')

        RasterLimit.check(*header.unpack('v2', offset: 6))
      end

      def with_converter_input(file, header, &)
        return normalize_ppm(file, header, &) if header&.raster_position && header.maximum > 255

        file.rewind
        with_file_input(file, &)
      end

      def with_file_input(file)
        input = IO.try_convert(file)
        return yield input if input

        with_conversion_tempfile do |buffer|
          buffer.binmode
          IO.copy_stream(file, buffer)
          buffer.rewind
          yield buffer
        end
      end
    end

    module PPMNormalization
      private

      def normalize_ppm(file, header)
        width, height = header.dimensions
        RasterLimit.check(width, height)
        file.pos = header.raster_position
        with_conversion_tempfile do |buffer|
          PPMNormalizer.write(file, buffer, width, height, header.maximum)
          yield buffer
        end
      end
    end

    private_constant :PPMNormalization
    extend PPMNormalization

    class Converter
      extend ConversionTempfile

      def self.run(file, command, destination)
        with_conversion_tempfile do |error|
          result, status = run_converter(file, command, destination, error)
          unless status.success? && !result.nil?
            raise ConversionError,
                  "img2sixel could not convert the image (#{status}): #{File.binread(error.path).strip}"
          end

          destination ? (destination.puts unless result) : result
        end
      end

      class << self
        private

        def run_converter(file, command, destination, error)
          IO.pipe(binmode: true) do |output, writer|
            wait = nil
            Thread.handle_interrupt(DeadlineExceeded => :never) do
              wait = Process.detach(Process.spawn(*command, in: file, out: writer, err: error))
            end
            writer.close
            read_conversion(output, destination, wait)
          ensure
            terminate(wait) if wait&.alive?
          end
        end

        def read_conversion(output, destination, wait)
          [destination ? write_sixel(output, destination) : (output.read unless output.eof?), wait.value]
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
    private_constant :Converter

    module PPMNormalizer
      def self.write(file, buffer, width, height, maximum)
        buffer.binmode
        buffer.write("P6\n#{width} #{height}\n255\n")
        write_samples(file, buffer, width * height * 3, maximum)
        buffer.rewind
      end

      def self.write_samples(file, buffer, remaining, maximum)
        while remaining.positive?
          count = [remaining, 8192].min
          samples = file.read(count * 2)
          raise ConversionError, 'Truncated 16-bit PPM raster' unless samples&.bytesize == count * 2

          buffer.write(scale_samples(samples, maximum))
          remaining -= count
        end
      end

      def self.scale_samples(samples, maximum)
        half = maximum / 2
        samples.unpack('n*').map { |sample| ((sample.clamp(0, maximum) * 255) + half) / maximum }.pack('C*')
      end
      private_class_method :write_samples, :scale_samples
    end

    class PNMHeader
      Metadata = Struct.new(:dimensions, :maximum, :raster_position)
      MAGIC = /P([1-6])[ \t\r\n\v\f]/
      BINARY_PPM_MAGIC = /P(6)[ \t\r\n\v\f]/
      BLOCK_SIZE = 4096
      WHITESPACE = /[ \t\r\n\v\f]+/
      TOKEN_END = /[ \t\r\n\v\f#]/
      MAX_DIMENSION = (2**31) - 1

      def self.read(file, magic = MAGIC)
        position = file.pos
        file.rewind
        new(file).read(magic)
      ensure
        file.pos = position
      end

      def initialize(file)
        @file = file
        @buffer = StringScanner.new(''.b)
      end

      def read(magic)
        return unless buffered? && @buffer.scan(magic)

        format = @buffer[1]
        dimensions = Array.new(2) { number }
        return unless dimensions.all?
        return Metadata.new(dimensions) if %w[1 4].include?(format)

        maximum = number
        return unless (1..65_535).cover?(maximum)

        Metadata.new(dimensions, maximum, (raster_position if format == '6'))
      end

      private

      def raster_position
        skip_comment unless @buffer.skip(/[ \t\r\n\v\f]/)
        @file.pos - @buffer.rest_size
      end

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
    private_constant :PNMHeader, :PPMNormalizer
  end
end
