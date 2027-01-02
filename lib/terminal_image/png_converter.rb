# frozen_string_literal: true

require 'open3'
require 'tempfile'
require 'timeout'
require 'terminal_image/executable_discovery'
require 'terminal_image/image_dimensions'
require 'terminal_image/image_magick_policy'
require 'terminal_image/preview_size'
require 'terminal_image/raster_limit'

module TerminalImage
  class ImageMagickValidation
    CACHE_LIMIT = 128
    Pending = Struct.new(:ready, :result)
    private_constant :Pending

    def initialize
      @results = {}
      @pending = {}
      @pid = Process.pid
      @lock = Mutex.new
    end

    def fetch(path)
      identity = executable_identity(path)
      validation = claim(identity)
      return validation unless validation.is_a?(Pending)

      probed = yield
      result = probed if executable_identity(path) == identity
      result == true
    rescue SystemCallError
      false
    ensure
      finish(identity, validation, result) if validation.is_a?(Pending)
    end

    private

    def claim(identity)
      @lock.synchronize do
        discard_inherited_probes
        return @results[identity] if @results.key?(identity)

        pending = @pending[identity]
        return wait_for(pending) if pending

        @pending[identity] = Pending.new(ConditionVariable.new)
      end
    end

    def discard_inherited_probes
      pid = Process.pid
      return if @pid == pid

      @pending.clear
      @pid = pid
    end

    def wait_for(validation)
      validation.ready.wait(@lock) while validation.result.nil?
      validation.result
    end

    def finish(identity, validation, result)
      @lock.synchronize do
        return unless @pid == Process.pid && @pending[identity].equal?(validation)

        store(identity, result) unless result.nil?
        validation.result = result == true
        @pending.delete(identity)
        validation.ready.broadcast
      end
    end

    def store(identity, result)
      @results.shift if @results.size >= CACHE_LIMIT
      @results[identity] = result
    end

    def executable_identity(path)
      stat = File.stat(path)
      [path, stat.dev, stat.ino, stat.size, stat.mtime, stat.ctime]
    end
  end
  private_constant :ImageMagickValidation

  # Converts images to PNG with the ImageMagick CLI, reading the first frame only.
  module PngConverter # rubocop:disable Metrics/ModuleLength
    COMMANDS = %w[magick convert].freeze
    DECODERS = { jpeg: 'JPEG', gif: 'GIF', webp: 'WebP' }.freeze
    RESOURCE_LIMITS = %w[-limit memory 256MiB -limit disk 1GiB].freeze
    WEBP_EXIF_FLAG = 0x08
    GIF_HEADER_SIZE = 13
    GIF_GLOBAL_COLOR_TABLE = 0x80
    GIF_MAX_PALETTE_SIZE = 256 * 3
    PROBE_MAX_BYTES = 64 * 1024
    PROBE_TIMEOUT = 2
    CONVERSION_TIMEOUT = 10

    @validations = ImageMagickValidation.new

    class << self # rubocop:disable Metrics/ClassLength
      def prepare(file, type:, bounds:)
        Tempfile.create('terminal-image') do |png|
          png.binmode
          convert_to_png(file, png, type, bounds)
          png.rewind
          yield png
        end
      end

      private

      def convert_to_png(file, png, type, bounds)
        decoder = DECODERS.fetch(type) { raise UnsupportedFormat, supported_format_message }.downcase
        dimensions = source_dimensions(file)
        with_verified_converter do |*converter|
          return convert(file, decoder:, converter:, dimensions:, bounds:) do |stdout|
            IO.copy_stream(stdout, png)
          end
        end
        raise UnsupportedFormat, "Install ImageMagick to show #{type} images without iTerm2 or libsixel"
      end

      def with_verified_converter
        rejected = false
        image_magick_command do |command, executable|
          ImageMagickPolicy.with_verified_policy(policy_probe(executable), required: false) do |env|
            return yield(command, executable, env)
          end
          rejected = true
        end
        raise UnsupportedFormat, ImageMagickPolicy::ERROR_MESSAGE if rejected
      end

      def supported_format_message
        formats = ['PNG', *DECODERS.values]
        last = formats.pop
        "The ANSI fallback supports only #{formats.join(', ')}, and #{last} images"
      end

      def source_dimensions(file)
        width, height = ImageDimensions.probe(file)
        RasterLimit.check(width, height)
        [width, height]
      end

      def webp_exif?(file)
        file.rewind
        header = file.read(21)
        header.byteslice(12, 4) == 'VP8X' && header.getbyte(20).anybits?(WEBP_EXIF_FLAG)
      end

      # FastImage reports the stored WebP canvas. ImageMagick needs a full read to apply EXIF orientation.
      def oriented_webp_dimensions(file, converter)
        _, executable, env = converter
        args = [executable, *RESOURCE_LIMITS, 'webp:-[0]', '-auto-orient', '-format', '%w %h', 'info:']
        output, status = read_image(file, args, env, CONVERSION_TIMEOUT)
        unless status&.success? && /\A[1-9]\d* [1-9]\d*\z/.match?(output)
          raise UnsupportedFormat, 'Could not determine WebP dimensions'
        end

        output.split.map(&:to_i)
      end

      def sampling_target(file, decoder, converter, dimensions, bounds)
        timeout = CONVERSION_TIMEOUT
        if decoder == 'webp' && webp_exif?(file)
          start = Process.clock_gettime(Process::CLOCK_MONOTONIC)
          dimensions = oriented_webp_dimensions(file, converter)
          timeout -= Process.clock_gettime(Process::CLOCK_MONOTONIC) - start
          raise Timeout::Error unless timeout.positive?
        end

        [PreviewSize.fit(*dimensions, bounds[0], bounds[1]), timeout]
      end

      def image_magick_command
        COMMANDS.each do |name|
          ExecutableDiscovery.candidates(name).each do |candidate|
            yield(name, candidate) if validated_image_magick?(candidate)
          end
        end
      end

      def convert(file, decoder:, converter:, dimensions:, bounds:, &)
        command, executable, env = converter
        target, timeout = sampling_target(file, decoder, converter, dimensions, bounds)
        args = conversion_args(file, executable, decoder, target)
        _, status = read_image(file, args, env, timeout, &)
        raise UnsupportedFormat, "#{command} could not convert the image to PNG" unless status.success?
      rescue SystemCallError => e
        raise UnsupportedFormat, "#{command} conversion process failed (#{e.class})"
      rescue Timeout::Error
        raise ConversionTimeout, "#{command} conversion timed out after #{CONVERSION_TIMEOUT} seconds"
      end

      def read_image(file, args, env, timeout, &)
        file.rewind
        pipe(args, timeout, input: file, env: env, &)
      end

      def validated_image_magick?(path)
        @validations.fetch(path) { probe_version(path) }
      end

      def probe_version(path)
        output, status = pipe([path, '-version'], PROBE_TIMEOUT, err: %i[child out])
        output.include?('ImageMagick') if status&.success?
      rescue SystemCallError, Timeout::Error
        nil
      end

      def conversion_args(file, executable, decoder, target)
        options = decoder == 'gif' ? gif_canvas_options(file) : []
        geometry = "#{target[0]}x#{target[1]}!>"
        [executable, *RESOURCE_LIMITS, "#{decoder}:-[0]", *options, '-auto-orient', '-sample', geometry, 'png:-']
      end

      def gif_canvas_options(file)
        file.rewind
        header = file.read(GIF_HEADER_SIZE + GIF_MAX_PALETTE_SIZE).to_s
        return [] unless header.start_with?('GIF87a', 'GIF89a')

        background = gif_background(header)
        return %w[-alpha set -background none -coalesce] unless background

        ['-background', background, '-coalesce']
      end

      def gif_background(header)
        # Read the logical screen background from the global palette.
        packed, index = header.byteslice(10, 2).to_s.bytes
        return unless packed && index && packed.anybits?(GIF_GLOBAL_COLOR_TABLE)
        return if index >= (2 << (packed & 0x07))

        rgb = header.byteslice(GIF_HEADER_SIZE + (index * 3), 3)
        "##{rgb.unpack1('H*')}" if rgb&.bytesize == 3
      end

      def policy_probe(executable)
        ->(env) { pipe([executable, '-list', 'policy'], PROBE_TIMEOUT, env: env) }
      end

      def pipe(args, seconds, input: nil, err: File::NULL, env: {}, &)
        Open3.popen2(env, *args, err: err) do |stdin, stdout, wait|
          [stdin, stdout].each(&:binmode)
          exchange(stdin, stdout, wait, seconds, input, &)
        end
      end

      def read_probe(stdout)
        output = stdout.read(PROBE_MAX_BYTES + 1).to_s
        output if output.bytesize <= PROBE_MAX_BYTES
      end

      def exchange(stdin, stdout, wait, seconds, input)
        writer = Thread.new { stream(input, stdin) }
        Timeout.timeout(seconds) do
          output = block_given? ? yield(stdout) : read_probe(stdout)
          next unless output

          writer.join
          [output, wait.value]
        end
      ensure
        # Open3 closes the pipes and joins the waiter when its block exits.
        terminate(wait) if wait.alive?
        writer&.kill&.join
      end

      def terminate(wait)
        Process.kill('KILL', wait.pid)
      rescue Errno::ESRCH
        nil
      end

      def stream(input, stdin)
        IO.copy_stream(input, stdin) if input
      rescue Errno::EPIPE
        nil
      ensure
        stdin.close
      end
    end
  end
end
