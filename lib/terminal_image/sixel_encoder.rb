# frozen_string_literal: true

require 'fastimage'
require 'io/nonblock'
require 'strscan'
require 'tempfile'
require 'timeout'
require 'terminal_image/preview_size'
require 'terminal_image/raster_limit'
require 'terminal_image/retained_output'
require 'terminal_image/sixel_input_size'

module TerminalImage
  module SixelEncoder
    CONVERSION_TIMEOUT = 10
    class DeadlineExceeded < Timeout::Error; end
    private_constant :DeadlineExceeded

    class Backend
      def initialize(executable, preview = nil)
        @executable = executable
        @preview = preview
      end

      def prepare(file, bounds, **)
        yield file, bounds
      end

      def encode(file, bounds = nil)
        render(file, nil, bounds)
      end

      def show(file, output, bounds = nil)
        render(file, output, bounds)
      end

      private

      def render(file, output, bounds)
        return SixelEncoder.render(file, @executable, output, preview: @preview) unless bounds

        SixelEncoder.render(file, @executable, output, preview: @preview) do |dimensions|
          fitted_dimensions(dimensions, bounds)
        end
      end

      def fitted_dimensions(dimensions, bounds)
        fitted = PreviewSize.fit(*dimensions, *bounds)
        fitted unless fitted == dimensions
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

      def render(file, executable, destination, dimensions = nil, preview: nil)
        position = file.pos
        with_conversion_deadline do
          source, header = check_raster(file, preview, require_dimensions: block_given?)
          dimensions = yield(source) if block_given?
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

      def check_raster(file, preview, require_dimensions:)
        dimensions, header = probe_raster(file, preview)
        dimensions ||= validate_dimensions(FastImage.size(file)) if require_dimensions
        RasterLimit.check(*dimensions) if dimensions
        [dimensions, header]
      end

      def probe_raster(file, preview)
        header = PNMHeader.read(file)
        dimensions = header&.dimensions || source_dimensions(file, preview)
        unless dimensions
          header = SixelInputSize.read(file)
          dimensions = header&.dimensions
        end
        dimensions ||= SixelInputSize.tga_dimensions(file)
        [dimensions, header]
      end

      def source_dimensions(file, preview)
        dimensions = SixelInputSize.header_dimensions(file)
        return dimensions if dimensions&.all?(&:positive?)

        type = preview ? preview.type : FastImage.type(file)
        fast_image_dimensions(file) if %i[jpeg bmp psd].include?(type)
      end

      def fast_image_dimensions(file)
        image = FastImage.new(file)
        dimensions = validate_dimensions(image.size)

        # img2sixel renders JPEGs in stored raster order.
        image.type == :jpeg && image.orientation >= 5 ? dimensions.reverse : dimensions
      end

      def validate_dimensions(dimensions)
        width, height = dimensions
        return dimensions if width&.positive? && height&.positive?

        raise UnsupportedFormat, 'Could not determine image dimensions'
      end
    end

    module InputPreparation
      private

      def with_converter_input(file, header, &convert)
        case header
        when PNMHeader::Metadata
          if header.normalize?
            file.pos = header.raster_position
            return with_temporary_input(convert) { |buffer| write_normalized_pnm(file, buffer, header) }
          end
        when SixelInputSize::Metadata
          header_size = header.header_size if header.spaced
        end
        with_file_input(file, header_size, &convert)
      end

      def with_file_input(file, header_size, &convert)
        file.rewind
        input = IO.try_convert(file) unless header_size
        return yield input if input

        with_temporary_input(convert) do |buffer|
          copy_sixel_header(file, buffer, header_size) if header_size
          IO.copy_stream(file, buffer)
        end
      end

      def with_temporary_input(convert)
        with_conversion_tempfile do |buffer|
          buffer.binmode
          yield buffer
          buffer.rewind
          convert.call(buffer)
        end
      end

      # Older img2sixel versions reject spaces in the DCS parameters.
      def copy_sixel_header(file, buffer, remaining)
        chunk = ''.b
        while remaining.positive?
          file.read([remaining, 16 * 1024].min, chunk)
          raise ConversionError, 'Truncated Sixel header' if chunk.empty?

          remaining -= chunk.bytesize
          chunk.delete!(' ')
          buffer.write(chunk)
        end
      end
    end

    module PNMNormalization
      PBM_BLOCK_BYTES = 1024
      PBM_BLOCK_PIXELS = PBM_BLOCK_BYTES * 8
      SAMPLE_VALUES = 1 << 16

      private

      def write_normalized_pnm(file, buffer, header)
        width, height = header.dimensions
        return write_pbm_as_pgm(file, buffer, width, height) if header.raster == :packed

        buffer.write(header.normalized_header)
        samples = width * height * header.channels
        if header.convert_samples?
          write_pnm_samples(file, buffer, samples, header)
        else
          IO.copy_stream(file, buffer, samples)
        end
      end

      def write_pbm_as_pgm(file, buffer, width, height)
        buffer.write("P5\n#{width} #{height}\n255\n")
        rows_per_block = [PBM_BLOCK_BYTES / width.ceildiv(8), 1].max
        output = String.new(capacity: PBM_BLOCK_PIXELS)
        0.step(height - 1, rows_per_block) do |row|
          rows = [height - row, rows_per_block].min
          0.step(width - 1, PBM_BLOCK_PIXELS) do |offset|
            pixels = [width - offset, PBM_BLOCK_PIXELS].min
            buffer.write(read_pbm_block(file, pixels, rows, output))
          end
        end
      end

      def read_pbm_block(file, pixels, rows, output)
        bytes = pixels.ceildiv(8) * rows
        packed = file.read(bytes)
        raise ConversionError, 'Truncated PBM raster' unless packed&.bytesize == bytes

        bits = packed.unpack1('B*')
        bits.tr!('01', "\xff\x00".b)
        return bits if (pixels % 8).zero?

        strip_pbm_padding(bits, pixels, rows, output)
      end

      def strip_pbm_padding(bits, pixels, rows, output)
        output.clear
        stride = pixels.ceildiv(8) * 8
        rows.times { |row| output.bytesplice(output.bytesize, 0, bits, row * stride, pixels) }
        output
      end

      def write_pnm_samples(file, buffer, remaining, header)
        scale = pnm_sample_scaler(header.maximum, remaining)
        while remaining.positive?
          count = [remaining, 8192].min
          samples = file.read(count * 2)
          raise ConversionError, "Truncated 16-bit #{header.format_name} raster" unless samples&.bytesize == count * 2

          buffer.write(samples.unpack('n*').map!(&scale).pack('C*'))
          remaining -= count
        end
      end

      def pnm_sample_scaler(maximum, count)
        half = maximum / 2
        scale = ->(sample) { ((sample.clamp(0, maximum) * 255) + half) / maximum }
        return scale if count < 2 * SAMPLE_VALUES

        table = Array.new(SAMPLE_VALUES, &scale)
        ->(sample) { table[sample] }
      end
    end

    private_constant :InputPreparation, :PNMNormalization
    extend InputPreparation
    extend PNMNormalization

    class SixelOutput
      MAX_HEADER_BYTES = 64
      SHORT_RASTER = /\A(?:\eP|\x90)[\d;]*q"\d+;\d+;\d+;[1-5]\z/n

      def initialize(output)
        @output = output
        @header = ''.b
      end

      def each_chunk
        chunk = ''.b
        until @output.eof?
          @output.readpartial(16 * 1024, chunk)
          correct_initial_band(chunk) unless @started
          yield chunk unless chunk.empty?
        end
      end

      private

      # libsixel 1.10.5 can advance a full band before painting a short raster.
      def correct_initial_band(chunk)
        offset = @header ? palette_offset(chunk) : 0
        return unless offset

        index = chunk.index(/[^#\d;]/, offset)
        return unless index

        @started = true
        chunk.slice!(index) if chunk.getbyte(index) == 0x2d
      end

      def palette_offset(chunk)
        offset = chunk.index(/[#-]/)
        length = offset || chunk.bytesize
        @started = @header.bytesize + length > MAX_HEADER_BYTES
        return if @started

        @header << chunk.byteslice(0, length)
        return unless offset

        @started = !SHORT_RASTER.match?(@header)

        @header = nil
        offset unless @started
      end
    end
    private_constant :SixelOutput

    class Converter
      MAX_DIAGNOSTIC_BYTES = 4096

      def self.run(file, command, destination)
        stream = SixelStream.new(destination) if destination
        with_diagnostics { |error, diagnostics| run_converter(file, command, stream, error, diagnostics) }
      rescue ConversionError, DeadlineExceeded
        stream&.close_sequence
        raise
      end

      class << self
        private

        def with_diagnostics
          Thread.handle_interrupt(DeadlineExceeded => :never) do
            IO.pipe(binmode: true) do |errors, writer|
              diagnostics = Thread.new { diagnostic_excerpt(errors) }
              yield writer, diagnostics
            ensure
              diagnostics&.kill&.join
            end
          end
        end

        def read_conversion(output, wait, stream, diagnostics)
          result = stream ? stream.copy_from(output) : read_encoded_output(output)
          check_conversion(result, wait.value, diagnostics.value)
          stream ? stream.finish(result) : result
        end

        def read_encoded_output(output)
          result = ''.b
          output.each_chunk { |chunk| RetainedOutput.append('Sixel', result, chunk) }
          result unless result.empty?
        end

        def check_conversion(result, status, excerpt)
          return if status.success? && !result.nil?

          raise ConversionError, "img2sixel could not convert the image (#{status}): #{excerpt}"
        end

        def diagnostic_excerpt(error)
          bytes = error.read(MAX_DIAGNOSTIC_BYTES + 1).to_s
          return bytes.strip if bytes.bytesize <= MAX_DIAGNOSTIC_BYTES

          buffer = ''.b
          error.read(16 * 1024, buffer) until error.eof?
          "#{bytes.byteslice(0, MAX_DIAGNOSTIC_BYTES).strip} [truncated]"
        end

        def run_converter(file, command, stream, error, diagnostics)
          IO.pipe(binmode: true) do |output, writer|
            wait = Process.detach(Process.spawn(*command, in: file, out: writer, err: error))
            writer.close
            error.close
            Thread.handle_interrupt(DeadlineExceeded => :immediate) do
              read_conversion(SixelOutput.new(output), wait, stream, diagnostics)
            end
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
        ends_with_newline = nil
        output.each_chunk do |chunk|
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
      Format = Data.define(:name, :channels, :raster, :implicit_maximum)
      FORMATS = {
        'P1' => Format.new('PBM', 1, :plain, 1),
        'P2' => Format.new('PGM', 1, :plain, nil),
        'P3' => Format.new('PPM', 3, :plain, nil),
        'P4' => Format.new('PBM', 1, :packed, 1),
        'P5' => Format.new('PGM', 1, :binary, nil),
        'P6' => Format.new('PPM', 3, :binary, nil)
      }.freeze

      Metadata = Struct.new(:dimensions, :maximum, :raster_position, :magic, :original_header) do
        def format_name = format.name
        def channels = format.channels

        def raster
          return format.raster unless format.raster == :binary

          maximum > 255 ? :uint16 : :uint8
        end

        def convert_samples? = %i[packed uint16].include?(raster)
        def rewrite_header? = raster != :plain && original_header != canonical_header(maximum)
        def normalize? = convert_samples? || rewrite_header?
        def normalized_header = canonical_header(raster == :uint16 ? 255 : maximum)

        private

        def format = FORMATS.fetch(magic)

        def canonical_header(value)
          header = "#{magic}\n#{dimensions.join(' ')}\n"
          format.implicit_maximum ? header : "#{header}#{value}\n"
        end
      end
      MAGIC = /(P[1-6])[ \t\r\n\v\f]/
      BINARY_PPM_MAGIC = /(P6)[ \t\r\n\v\f]/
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

        signature = @buffer[1]
        format = FORMATS.fetch(signature)
        dimensions = Array.new(2) { number }
        return unless dimensions.all?

        maximum = format.implicit_maximum || number
        return unless (1..65_535).cover?(maximum)

        offset = raster_position unless format.raster == :plain
        Metadata.new(dimensions, maximum, offset, signature, original_header(offset))
      end

      private

      def original_header(offset)
        # Headers spanning multiple blocks always need normalization.
        @buffer.string.byteslice(0, offset) if offset == @buffer.pos
      end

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
