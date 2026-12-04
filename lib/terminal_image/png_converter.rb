# frozen_string_literal: true

require 'open3'
require 'stringio'
require 'timeout'
require 'terminal_image/image_magick_policy'

module TerminalImage
  # Converts images to PNG with the ImageMagick CLI, reading the first frame only.
  module PngConverter
    COMMANDS = %w[magick convert].freeze
    DECODERS = { jpeg: 'jpeg', gif: 'gif', webp: 'webp' }.freeze
    RESOURCE_LIMITS = %w[-limit memory 256MiB -limit disk 1GiB].freeze
    PROBE_TIMEOUT = 2
    CONVERSION_TIMEOUT = 10

    @validations = {}
    @validation_lock = Mutex.new

    class << self
      def convert(file, type:, command:, width:, executable: command)
        file.rewind
        decoder = DECODERS.fetch(type)
        args = [executable, *RESOURCE_LIMITS, "#{decoder}:-[0]", '-sample', "#{width}x>", 'png:-']
        png, status = ImageMagickPolicy.with_verified_policy(policy_probe(executable)) do |env|
          pipe(args, CONVERSION_TIMEOUT, input: file, env: env)
        end
        raise UnsupportedFormat, "#{command} could not convert the image to PNG" unless status.success?

        StringIO.new(png)
      rescue Timeout::Error
        raise ConversionTimeout, "#{command} conversion timed out after #{CONVERSION_TIMEOUT} seconds"
      end

      def image_magick?(command)
        output, status = pipe([command, '-version'], PROBE_TIMEOUT, err: %i[child out])
        status.success? && output.include?('ImageMagick')
      rescue SystemCallError, Timeout::Error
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

      def policy_probe(executable)
        ->(env) { pipe([executable, '-list', 'policy'], PROBE_TIMEOUT, env: env) }
      end

      def pipe(args, seconds, input: nil, err: File::NULL, env: {})
        Open3.popen2(env, *args, err: err) do |stdin, stdout, wait|
          [stdin, stdout].each(&:binmode)
          exchange(stdin, stdout, wait, seconds, input)
        end
      end

      def exchange(stdin, stdout, wait, seconds, input)
        writer = Thread.new { stream(input, stdin) }
        Timeout.timeout(seconds) do
          output = stdout.read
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
