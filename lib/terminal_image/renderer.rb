# frozen_string_literal: true

require 'fastimage'
require 'tempfile'
require 'terminal_image/executable_discovery'

module TerminalImage
  module Renderer
    class PreviewImage
      def initialize(file)
        @file = file
      end

      def type
        return @type if defined?(@type)

        position = @file.pos if @file.respond_to?(:pos) && @file.respond_to?(:pos=)
        @file.rewind if @file.respond_to?(:rewind)
        @type = FastImage.type(@file)
      ensure
        @file.pos = position if position
      end
    end
    private_constant :PreviewImage

    def self.which(command, &predicate)
      candidates = ExecutableDiscovery.candidates(command)
      predicate ? candidates.find(&predicate) : candidates.first
    end

    private

    # Backends prepare the source and render arguments, or return nil to use ANSI.
    def with_preview(file, sixel:, size:)
      PreviewSize.validate(size)
      image = PreviewImage.new(file)
      backend = select_native_backend(image, sixel: sixel)
      prepared = backend&.prepare(file, size)
      return yield AnsiBackend, *AnsiBackend.prepare(file, size, type: image.type) unless prepared

      yield backend, *prepared
    ensure
      source = prepared&.first
      source.close! if source.is_a?(Tempfile) && !source.equal?(file)
    end

    def select_native_backend(image, sixel:)
      return if sixel == false

      if sixel.nil?
        return KittyEncoder if direct_kitty? && image.type == :png
        return Iterm2Encoder if ENV.fetch('TERM_PROGRAM', nil) == 'iTerm.app'
      end

      converter = Renderer.which('img2sixel')
      SixelEncoder::Backend.new(converter) if converter
    end

    def direct_kitty?
      ENV['TERM'] == 'xterm-kitty' && ENV['TMUX'].to_s.empty? && ENV['STY'].to_s.empty?
    end
  end
end
