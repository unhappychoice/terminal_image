# frozen_string_literal: true

require 'open3'
require 'stringio'

module TerminalImage
  # Converts images to PNG with the ImageMagick CLI, reading the first frame only.
  module PngConverter
    COMMANDS = %w[magick convert].freeze
    RESOURCE_LIMITS = %w[-limit memory 256MiB -limit disk 1GiB].freeze

    @validations = {}
    @validation_lock = Mutex.new

    class << self
      def convert(file, command:, width:, executable: command)
        file.rewind
        args = [executable, *RESOURCE_LIMITS, '-[0]', '-auto-orient', '-sample', "#{width}x>", 'png:-']
        png, status = pipe(args, file)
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
