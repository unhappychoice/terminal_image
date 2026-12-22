# frozen_string_literal: true

require 'terminal_image/executable_discovery'

module TerminalImage
  module Renderer
    def self.which(command, &predicate)
      candidates = ExecutableDiscovery.candidates(command)
      predicate ? candidates.find(&predicate) : candidates.first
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
