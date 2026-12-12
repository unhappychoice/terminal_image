# frozen_string_literal: true

require 'terminal_image/png_downsampler'

module TerminalImage
  module PngPreviewDecoder
    def self.each_row(stream, width, height, &block)
      return enum_for(__method__, stream, width, height) unless block

      header = stream.header_chunk
      if header.interlace == ChunkyPNG::INTERLACING_NONE && PngDownsampler.supports?(header, width)
        PngDownsampler.new(stream, width, height).each_row(&block)
      else
        image = decode(stream, width, height)
        image.height.times { |y| yield image.row(y) }
      end
    end

    def self.decode(stream, width, height)
      header = stream.header_chunk
      full_size = width == header.width && height == header.height
      return PngDownsampler.new(stream, width, height).decode if PngDownsampler.supports?(header, width)

      image = ChunkyPNG::Image.from_datastream(stream)
      full_size ? image : image.resample_nearest_neighbor!(width, height)
    end
  end
end
