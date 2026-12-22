# frozen_string_literal: true

require 'terminal_image/png_downsampler'

module TerminalImage
  module PngPreviewDecoder
    def self.each_row(stream, width, height, &block)
      return enum_for(__method__, stream, width, height) unless block

      downsampler(stream, width, height).each_row(&block)
    end

    def self.decode(stream, width, height)
      downsampler(stream, width, height).decode
    end

    def self.downsampler(stream, width, height)
      header = stream.header_chunk
      unless width.between?(1, header.width) && height.between?(1, header.height)
        raise ChunkyPNG::ExpectationFailed, "Invalid PNG preview dimensions: #{width}x#{height}"
      end

      PngDownsampler.new(stream, width, height)
    end
    private_class_method :downsampler
  end
end
