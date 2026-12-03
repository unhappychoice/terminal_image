# frozen_string_literal: true

require 'fileutils'
require 'open3'
require 'stringio'
require 'tmpdir'

module TerminalImage
  # Converts images to PNG with the ImageMagick CLI, reading the first frame only.
  module PngConverter
    COMMANDS = %w[magick convert].freeze
    DECODERS = { jpeg: 'jpeg', gif: 'gif', webp: 'webp' }.freeze
    POLICY_DIRECTORY = File.expand_path('imagemagick', __dir__).freeze
    RESOURCE_LIMITS = %w[-limit memory 256MiB -limit disk 1GiB].freeze

    @validations = {}
    @validation_lock = Mutex.new

    class << self
      def convert(file, type:, command:, width:, executable: command)
        file.rewind
        decoder = DECODERS.fetch(type)
        png, status = pipe([executable, *RESOURCE_LIMITS, "#{decoder}:-[0]", '-sample', "#{width}x>", 'png:-'], file)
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
        with_conversion_policy(args.first) { |env| stream_image(env, args, input) }
      end

      def with_conversion_policy(executable)
        verify_policy_search!

        Dir.mktmpdir('terminal-image') do |directory|
          policy = install_policy(directory)
          # The XDG policy follows system policies. Suppress the subsequent home-directory lookup.
          env = { 'XDG_CONFIG_HOME' => directory, 'HOME' => nil }
          verify_policy!(env, executable, policy)
          yield env
        end
      rescue SystemCallError
        policy_error!
      end

      def verify_policy_search!
        # Windows builds can load additional policies after the user configuration.
        policy_error! if Gem.win_platform? || RUBY_PLATFORM.include?('cygwin')

        # Keep user policy restrictions in force by refusing to replace a configured policy.
        xdg, home = ENV.values_at('XDG_CONFIG_HOME', 'HOME')
        locations = [[xdg, 'ImageMagick'], [home, '.config/ImageMagick'], [home, '.magick']]
        policy_error! if locations.any? { |root, dir| root && File.exist?(File.join(root, dir, 'policy.xml')) }
      end

      def install_policy(directory)
        policy = File.join(directory, 'ImageMagick', 'policy.xml')
        FileUtils.mkdir_p(File.dirname(policy))
        FileUtils.cp(File.join(POLICY_DIRECTORY, 'policy.xml'), policy)
        policy
      end

      def verify_policy!(env, executable, policy)
        output, _, status = Open3.capture3(env, executable, '-list', 'policy')
        policy_error! unless status.success? && policy_loaded_last?(output, policy)
      end

      def policy_loaded_last?(output, policy)
        sections = output.split(/^Path: /).drop(1)
        path, rules = sections.reject { |section| section.start_with?("[built-in]\n") }.last.to_s.split("\n", 2)
        path == policy && rules.to_s.scan(/Policy: (Delegate|Path)\s+rights: None\s+pattern: (\S+)/) ==
          [['Delegate', '*'], ['Path', '@*']]
      end

      def policy_error!
        raise UnsupportedFormat, 'Could not verify the ImageMagick conversion policy'
      end

      def stream_image(env, args, input)
        Open3.popen2(env, *args, err: File::NULL) do |stdin, stdout, wait|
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
