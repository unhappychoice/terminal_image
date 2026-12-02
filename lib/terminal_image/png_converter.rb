# frozen_string_literal: true

require 'open3'
require 'stringio'

module TerminalImage
  # Converts images to PNG with the ImageMagick CLI, reading the first frame only.
  module PngConverter
    COMMANDS = %w[magick convert].freeze
    RESOURCE_LIMITS = %w[-limit memory 256MiB -limit disk 1GiB].freeze
    GIF_HEADER_SIZE = 13
    GIF_GLOBAL_COLOR_TABLE = 0x80
    GIF_MAX_PALETTE_SIZE = 256 * 3

    @validations = {}
    @validation_lock = Mutex.new

    class << self
      def convert(file, command:, width:, executable: command)
        options = canvas_options(file)
        png, status = pipe([executable, *RESOURCE_LIMITS, '-[0]', *options, '-sample', "#{width}x>", 'png:-'], file)
        raise UnsupportedFormat, "#{command} could not convert the image to PNG" unless status.success?

        StringIO.new(png)
      end

      def image_magick?(command)
        output, status = Open3.capture2e(command, '-version')
        status.success? && output.include?('ImageMagick')
      rescue SystemCallError
        false
      end

      def validated_image_magick?(name, path)
        @validation_lock.synchronize do
          identity = executable_identity(path)
          return true if identity == @validations[name]
          return false unless image_magick?(path)

          @validations[name] = identity
          true
        end
      rescue SystemCallError
        false
      end

      private

      def canvas_options(file)
        file.rewind
        header = file.read(GIF_HEADER_SIZE + GIF_MAX_PALETTE_SIZE).to_s
        return [] unless header.start_with?('GIF87a', 'GIF89a')

        background = gif_background(header)
        return %w[-alpha set -background none -coalesce] unless background

        ['-background', background, '-coalesce']
      ensure
        file.rewind
      end

      def gif_background(header)
        # Read the logical screen background from the global palette.
        packed, index = header.byteslice(10, 2).to_s.bytes
        return unless packed && index && packed.anybits?(GIF_GLOBAL_COLOR_TABLE)
        return if index >= (2 << (packed & 0x07))

        rgb = header.byteslice(GIF_HEADER_SIZE + (index * 3), 3)
        "##{rgb.unpack1('H*')}" if rgb&.bytesize == 3
      end

      def executable_identity(path)
        stat = File.stat(path)
        [path, stat.dev, stat.ino, stat.size, stat.mtime, stat.ctime]
      end

      def pipe(args, input)
        Open3.popen2(*args, err: File::NULL) do |stdin, stdout, wait|
          [stdin, stdout].each(&:binmode)
          writer = Thread.new { stream(input, stdin) }
          png = stdout.read
          writer.join
          [png, wait.value]
        end
      end

      def stream(input, stdin)
        IO.copy_stream(input, stdin)
      rescue Errno::EPIPE
        nil
      ensure
        stdin.close
      end
    end
  end
end
