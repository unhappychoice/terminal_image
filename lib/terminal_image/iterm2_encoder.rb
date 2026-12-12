# frozen_string_literal: true

require 'base64'
require 'fastimage'
require 'terminal_image/preview_size'

module TerminalImage
  module Iterm2Encoder
    READ_SIZE = 3 * 16_384 # Encode complete Base64 groups until the final read.
    private_constant :READ_SIZE

    class << self
      def prepare(file, size)
        return [file] unless size

        bounds = PreviewSize.pixel_bounds(size)
        [file, PreviewSize.fit(*image_dimensions(file), *bounds)] if bounds
      end

      def show(file, output, dimensions = nil)
        output.write(iterm2_header(file, dimensions))
        begin
          each_encoded_chunk(file) { |chunk| output.write(chunk) }
        ensure
          output.puts "\a"
        end
      end

      def encode(file, dimensions = nil)
        frame = iterm2_header(file, dimensions)
        each_encoded_chunk(file) { |chunk| frame << chunk }
        frame << "\a"
      end

      def image_dimensions(file)
        file.rewind if file.respond_to?(:rewind)
        width, height = FastImage.size(file)
        return [width, height] if width&.positive? && height&.positive?

        raise InvalidImage, 'Could not determine image dimensions'
      end

      private

      def each_encoded_chunk(file)
        file.rewind
        # A length-limited read returns raw bytes even when IO transcoding is enabled.
        while (chunk = file.read(READ_SIZE))
          yield Base64.strict_encode64(chunk)
        end
      end

      def iterm2_header(file, dimensions)
        width, height = dimensions || image_dimensions(file)
        "\033]1337;File=inline=1;width=#{width}px;height=#{height}px:"
      end
    end
  end
end
