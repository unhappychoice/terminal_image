# frozen_string_literal: true

require 'fileutils'
require 'timeout'
require 'tmpdir'

module TerminalImage
  module ImageMagickPolicy
    POLICY_DIRECTORY = File.expand_path('imagemagick', __dir__).freeze

    class << self
      def with_verified_policy(probe)
        begin
          verify_policy_search!
          directory = Dir.mktmpdir('terminal-image')
          env = verified_environment(probe, directory)
        rescue SystemCallError
          policy_error!
        end

        yield env
      ensure
        FileUtils.remove_entry_secure(directory) if directory
      end

      private

      def verified_environment(probe, directory)
        policy = install_policy(directory)
        # The XDG policy follows system policies. Suppress the subsequent home-directory lookup.
        env = { 'XDG_CONFIG_HOME' => directory, 'HOME' => nil }
        verify_policy!(probe, env, policy)
        env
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

      def verify_policy!(probe, env, policy)
        output, status = probe.call(env)
        policy_error! unless status.success? && policy_loaded_last?(output, policy)
      rescue Timeout::Error
        policy_error!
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
    end
  end
end
