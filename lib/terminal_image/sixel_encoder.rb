# frozen_string_literal: true

require 'io/nonblock'
require 'tempfile'
require 'timeout'
require 'terminal_image/preview_size'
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
          source = SixelInputSize.probe(file, preview: preview, require_dimensions: block_given?)
          dimensions = yield(source.dimensions) if block_given?
          command = converter_command(executable, dimensions)
          with_converter_input(file, source.header) { |input| Converter.run(input, command, destination) }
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
          buffer = ''.b unless stream
          received_output = false
          output.each_chunk do |chunk|
            received_output = true
            stream ? stream.write(chunk) : RetainedOutput.append('Sixel', buffer, chunk)
          end
          check_conversion(received_output, wait.value, diagnostics.value)
          stream ? stream.finish : buffer
        end

        def check_conversion(received_output, status, excerpt)
          return if status.success? && received_output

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

      def write(chunk)
        @ends_with_newline = chunk.end_with?("\n")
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

      def finish
        @destination.puts unless @ends_with_newline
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
    private_constant :SixelStream
  end
end
