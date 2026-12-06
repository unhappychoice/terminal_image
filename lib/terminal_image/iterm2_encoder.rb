# frozen_string_literal: true

require 'terminal_image/inline_payload'
require 'fastimage'

module TerminalImage
  module Iterm2Encoder
    READ_SIZE = 3 * 16_384 # Encode complete Base64 groups until the final read.
    private_constant :READ_SIZE

    class << self
      def show(file, output, dimensions = nil)
        output.write(iterm2_header(file, dimensions))
        begin
          # A length-limited read returns raw bytes even when IO transcoding is enabled.
          while (chunk = file.read(READ_SIZE))
            output.write(Base64.strict_encode64(chunk))
          end
        ensure
          output.puts "\a"
        end
      end

      def encode(file, dimensions = nil)
        "#{iterm2_header(file, dimensions)}#{InlinePayload.encode(file)}\a"
      end

      def image_dimensions(file)
        width, height = FastImage.size(file)
        return [width, height] if width&.positive? && height&.positive?

        raise InvalidImage, 'Could not determine image dimensions'
      end

      private

      def iterm2_header(file, dimensions)
        width, height = dimensions || image_dimensions(file)
        "\033]1337;File=inline=1;width=#{width}px;height=#{height}px:"
      end
    end
  end
end
