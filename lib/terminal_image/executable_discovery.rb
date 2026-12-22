# frozen_string_literal: true

module TerminalImage
  module ExecutableDiscovery
    class << self
      def candidates(command)
        extensions = executable_extensions
        paths = path_entries.lazy.flat_map do |directory|
          extensions.lazy.map { |ext| File.join(directory, "#{command}#{ext}") }
        end
        paths.select { |path| executable_file?(path) }
      end

      private

      def executable_extensions
        pathext = ENV.fetch('PATHEXT', nil) if Gem.win_platform?
        pathext ? pathext.split(';') : ['']
      end

      def path_entries
        path = ENV['PATH'] || (return [])
        return [Dir.pwd] if path.empty?

        path.split(File::PATH_SEPARATOR, -1).map { |entry| entry.empty? ? Dir.pwd : entry }
      end

      def executable_file?(path)
        File.executable?(path) && !File.directory?(path)
      end
    end
  end
end
