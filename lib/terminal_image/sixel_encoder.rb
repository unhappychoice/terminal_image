# frozen_string_literal: true

require 'chunky_png'
require 'fastimage'
require 'io/nonblock'
require 'strscan'
require 'tempfile'
require 'timeout'
require 'terminal_image/preview_size'
require 'terminal_image/raster_limit'
require 'terminal_image/sixel_input_size'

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

        SixelEncoder.render(file, @executable, nil) { |dimensions| fitted_dimensions(file, bounds, dimensions) }
      end

      def show(file, output, bounds = nil)
        return SixelEncoder.render(file, @executable, output) unless bounds

        SixelEncoder.render(file, @executable, output) { |dimensions| fitted_dimensions(file, bounds, dimensions) }
      end

      private

      def fitted_dimensions(file, bounds, dimensions)
        dimensions ||= image_dimensions(file)
        fitted = PreviewSize.fit(*dimensions, *bounds)
        fitted unless fitted == dimensions
      end

      def image_dimensions(file)
        position = file.pos
        width, height = probe_dimensions(file)
        return [width, height] if width&.positive? && height&.positive?

        raise UnsupportedFormat, 'Could not determine image dimensions'
      ensure
        file.pos = position if position
      end

      def probe_dimensions(file)
        raster_dimensions(file) || SixelInputSize.sixel_dimensions(file)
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
          header = PNMHeader.read(file, block_given? ? PNMHeader::MAGIC : PNMHeader::BINARY_SAMPLE_MAGIC)
          source_dimensions = check_raster(file, header)
          dimensions = yield(source_dimensions) if block_given?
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

      def check_raster(file, header)
        if header
          RasterLimit.check(*header.dimensions)
          return header.dimensions
        end

        check_png_raster(file)
        check_gif_canvas(file)
        return validate_jpeg_source(file) if FastImage.type(file) == :jpeg

        validate_tga_source(file)
      end

      def validate_tga_source(file)
        dimensions = SixelInputSize.tga_dimensions(file)
        RasterLimit.check(*dimensions) if dimensions
        dimensions
      end

      def validate_jpeg_source(file)
        width, height = FastImage.size(file)
        raise UnsupportedFormat, 'Could not determine image dimensions' unless width&.positive? && height&.positive?

        RasterLimit.check(width, height)
      end

      def check_png_raster(file)
        file.rewind
        header = file.read(24)&.b
        return unless header&.bytesize == 24 && header.start_with?(ChunkyPNG::Datastream::SIGNATURE)
        return unless header.byteslice(12, 4) == 'IHDR'

        RasterLimit.check(*header.unpack('NN', offset: 16))
      end

      def check_gif_canvas(file)
        file.rewind
        header = file.read(10)&.b
        return unless header&.bytesize == 10 && header.start_with?('GIF87a', 'GIF89a')

        RasterLimit.check(*header.unpack('v2', offset: 6))
      end

      def with_converter_input(file, header, &)
        return normalize_pnm(file, header, &) if header&.raster_position && header.maximum > 255

        sixel_header = SixelInputSize.sixel_header(file) unless header
        return with_normalized_sixel(file, sixel_header, &) if sixel_header&.include?(' ')

        file.rewind
        with_file_input(file, &)
      end

      def with_normalized_sixel(file, header)
        with_conversion_tempfile do |buffer|
          buffer.binmode
          # Older img2sixel versions reject spaces in the DCS parameters.
          buffer.write(header.delete(' '))
          IO.copy_stream(file, buffer)
          buffer.rewind
          yield buffer
        end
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

    module PNMNormalization
      private

      def normalize_pnm(file, header)
        file.pos = header.raster_position
        with_conversion_tempfile do |buffer|
          write_normalized_pnm(file, buffer, header)
          yield buffer
        end
      end

      def write_normalized_pnm(file, buffer, header)
        width, height = header.dimensions
        channels = header.magic == 'P5' ? 1 : 3
        buffer.binmode
        buffer.write("#{header.magic}\n#{width} #{height}\n255\n")
        write_pnm_samples(file, buffer, width * height * channels, header)
        buffer.rewind
      end

      def write_pnm_samples(file, buffer, remaining, header)
        format = header.magic == 'P5' ? 'PGM' : 'PPM'
        while remaining.positive?
          count = [remaining, 8192].min
          samples = file.read(count * 2)
          raise ConversionError, "Truncated 16-bit #{format} raster" unless samples&.bytesize == count * 2

          buffer.write(scale_pnm_samples(samples, header.maximum))
          remaining -= count
        end
      end

      def scale_pnm_samples(samples, maximum)
        half = maximum / 2
        samples.unpack('n*').map { |sample| ((sample.clamp(0, maximum) * 255) + half) / maximum }.pack('C*')
      end
    end

    private_constant :PNMNormalization
    extend PNMNormalization

    class Converter
      extend ConversionTempfile

      def self.run(file, command, destination)
        stream = SixelStream.new(destination) if destination
        with_conversion_tempfile { |error| run_converter(file, command, stream, error) }
      rescue ConversionError, DeadlineExceeded
        stream&.close_sequence
        raise
      end

      class << self
        private

        def read_conversion(output, wait, stream, error)
          result = stream ? stream.copy_from(output) : (output.read unless output.eof?)
          check_conversion(result, wait.value, error)
          stream ? stream.finish(result) : result
        end

        def check_conversion(result, status, error)
          return if status.success? && !result.nil?

          raise ConversionError, "img2sixel could not convert the image (#{status}): #{File.binread(error.path).strip}"
        end

        def run_converter(file, command, stream, error)
          IO.pipe(binmode: true) do |output, writer|
            wait = nil
            Thread.handle_interrupt(DeadlineExceeded => :never) do
              wait = Process.detach(Process.spawn(*command, in: file, out: writer, err: error))
            end
            writer.close
            read_conversion(output, wait, stream, error)
          ensure
            terminate(wait) if wait&.alive?
          end
        end

        def terminate(wait)
          Process.kill('KILL', wait.pid)
        rescue Errno::ESRCH
          nil
        ensure
          wait.join
        end
      end
    end
    private_constant :Converter

    class SixelStream
      DCS = /\eP|\x90/n
      CONTROL = /#{DCS}|\e\\|[\x9c\x18\x1a]/n
      TERMINATOR_TIMEOUT = 0.1

      def initialize(destination)
        @destination = destination
      end

      def copy_from(output)
        chunk = String.new
        until output.eof?
          output.readpartial(16 * 1024, chunk)
          write(chunk)
          ends_with_newline = chunk.end_with?("\n")
        end
        ends_with_newline
      end

      def write(chunk)
        @destination.flush if @destination.is_a?(IO)
        until chunk.empty?
          written = write_bytes(chunk)
          chunk = chunk.byteslice(written..)
        end
        @destination.flush
      end

      def close_sequence
        return unless @sequence_open

        Timeout.timeout(TERMINATOR_TIMEOUT, Timeout::Error) { write(@trailing_escape ? '\\' : "\e\\") }
      rescue Timeout::Error, IOError, SystemCallError
        # A blocked or closed destination may be unable to accept the terminator.
      end

      def finish(ends_with_newline)
        @destination.puts unless ends_with_newline
      end

      private

      def write_bytes(chunk)
        unless @destination.is_a?(IO)
          written = @destination.write(chunk)
          track_sequence(chunk.byteslice(0, written)) if written.positive?
          return written
        end

        loop do
          written = write_nonblock(chunk)
          return written unless written == :wait_writable

          @destination.wait_writable
        end
      end

      def write_nonblock(chunk)
        # Defer the timeout only while recording the bytes accepted by a nonblocking write.
        Thread.handle_interrupt(Timeout::Error => :never) do
          written = @destination.nonblock { @destination.write_nonblock(chunk, exception: false) }
          track_sequence(chunk.byteslice(0, written)) if written.is_a?(Integer) && written.positive?
          written
        end
      end

      def track_sequence(chunk)
        controls = @trailing_escape ? "\e#{chunk}" : chunk
        controls.scan(CONTROL) { |control| @sequence_open = DCS.match?(control) }
        @trailing_escape = chunk.end_with?("\e")
      end
    end

    class PNMHeader
      Metadata = Struct.new(:dimensions, :maximum, :raster_position, :magic)
      MAGIC = /P([1-6])[ \t\r\n\v\f]/
      BINARY_PPM_MAGIC = /P(6)[ \t\r\n\v\f]/
      BINARY_SAMPLE_MAGIC = /P([56])[ \t\r\n\v\f]/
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

        offset = raster_position if %w[5 6].include?(format)
        Metadata.new(dimensions, maximum, offset, "P#{format}")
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
    private_constant :SixelStream, :PNMHeader
  end
end
