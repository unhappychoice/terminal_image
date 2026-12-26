# frozen_string_literal: true

require 'fastimage'
require 'tempfile'
require 'terminal_image/executable_discovery'
require 'terminal_image/preview_size'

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

    def with_preview(file, sixel:, size:, retain_output: false, &)
      PreviewSize.validate(size)
      image = PreviewImage.new(file)
      backend = select_native_backend(image, sixel: sixel)
      if backend
        return yield backend, file unless size

        bounds = PreviewSize.pixel_bounds(size)
        return with_native_preview(backend, file, bounds, retain_output, &) if bounds
      end

      AnsiBackend.prepare(file, size, type: image.type) { |*args| yield AnsiBackend, *args }
    end

    def with_native_preview(backend, file, bounds, retain_output)
      check_size = Base64Payload.method(:check_raw_size) if retain_output && backend == KittyEncoder
      prepared = backend.prepare(file, bounds, &check_size)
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
      SixelEncoder::Backend.new(converter, image) if converter
    end

    def direct_kitty?
      ENV['TERM'] == 'xterm-kitty' && ENV['TMUX'].to_s.empty? && ENV['STY'].to_s.empty?
    end
  end
end
