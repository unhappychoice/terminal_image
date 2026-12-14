# frozen_string_literal: true

require 'terminal_image/png_downsampler'

module TerminalImage
  module PngPreviewDecoder
    def self.each_row(stream, width, height, &block)
      return enum_for(__method__, stream, width, height) unless block

      decoder = downsampler(stream, width, height)
      if stream.header_chunk.interlace == ChunkyPNG::INTERLACING_NONE
        decoder.each_row(&block)
      else
        image = decoder.decode
        image.height.times { |y| yield image.row(y) }
      end
    end

    def self.decode(stream, width, height)
      downsampler(stream, width, height).decode
    end

    def self.downsampler(stream, width, height)
      unless width.positive? && height.positive?
        raise ChunkyPNG::ExpectationFailed, "Invalid PNG preview dimensions: #{width}x#{height}"
      end

      PngDownsampler.new(stream, width, height)
    end
    private_class_method :downsampler
  end
end
