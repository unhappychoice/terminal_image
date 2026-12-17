# frozen_string_literal: true

module TerminalImage
  module Renderer
    class << self
      def which(cmd)
        exts = executable_extensions
        candidates = path_entries.lazy.flat_map { |path| exts.lazy.map { |ext| File.join(path, "#{cmd}#{ext}") } }
        candidates.find { |exe| executable_file?(exe) && (!block_given? || yield(exe)) }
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

    private

    # Backends prepare the source and render arguments, or return nil to use ANSI.
    def with_preview(file, sixel:, size:)
      PreviewSize.validate(size)
      backend = select_backend(file, sixel: sixel)
      prepared = backend.prepare(file, size)
      unless prepared
        backend = AnsiBackend
        prepared = backend.prepare(file, size)
      end

      yield backend, *prepared
    end

    def select_backend(file, sixel:)
      return AnsiBackend if sixel == false
      return KittyEncoder if sixel.nil? && kitty_png?(file)
      return Iterm2Encoder if sixel.nil? && ENV.fetch('TERM_PROGRAM', nil) == 'iTerm.app'

      converter = Renderer.which('img2sixel')
      converter ? SixelEncoder::Backend.new(converter) : AnsiBackend
    end

    def kitty_png?(file)
      return false unless direct_kitty?

      position = file.pos if file.respond_to?(:pos) && file.respond_to?(:pos=)
      file.rewind if file.respond_to?(:rewind)
      FastImage.type(file) == :png
    ensure
      file.pos = position if position
    end

    def direct_kitty?
      ENV['TERM'] == 'xterm-kitty' && ENV['TMUX'].to_s.empty? && ENV['STY'].to_s.empty?
    end
  end
end
