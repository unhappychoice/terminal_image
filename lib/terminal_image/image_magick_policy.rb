# frozen_string_literal: true

require 'fileutils'
require 'timeout'
require 'tmpdir'

module TerminalImage
  module ImageMagickPolicy
    POLICY_DIRECTORY = File.expand_path('imagemagick', __dir__).freeze
    ERROR_MESSAGE = 'Could not verify the ImageMagick conversion policy'

    class << self
      def with_verified_policy(probe, required: true)
        directory = policy_directory
        env, policy = policy_environment(directory)
        return yield env if policy_verified?(probe, env, policy)

        policy_error! if required
      ensure
        FileUtils.remove_entry_secure(directory) if directory
      end

      private

      def policy_directory
        verify_policy_search!
        Dir.mktmpdir('terminal-image')
      rescue SystemCallError
        policy_error!
      end

      def policy_environment(directory)
        policy = install_policy(directory)
        # The XDG policy follows system policies. Suppress the subsequent home-directory lookup.
        [{ 'XDG_CONFIG_HOME' => directory, 'HOME' => nil }, policy]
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

      def policy_verified?(probe, env, policy)
        output, status = probe.call(env)
        status&.success? && policy_loaded_last?(output, policy)
      rescue SystemCallError, Timeout::Error
        false
      end

      def policy_loaded_last?(output, policy)
        sections = output.split(/^Path: /).drop(1)
        path, rules = sections.reject { |section| section.start_with?("[built-in]\n") }.last.to_s.split("\n", 2)
        path == policy.b && rules.to_s.scan(/Policy: (Delegate|Path)\s+rights: None\s+pattern: (\S+)/) ==
          [['Delegate', '*'], ['Path', '@*']]
      end

      def policy_error!
        raise UnsupportedFormat, ERROR_MESSAGE
      end
    end
  end
end
