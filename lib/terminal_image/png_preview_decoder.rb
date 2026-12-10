# frozen_string_literal: true

require 'terminal_image/png_downsampler'

module TerminalImage
  module PngPreviewDecoder
    def self.decode(stream, width, height)
      header = stream.header_chunk
      full_size = width == header.width && height == header.height
      return ChunkyPNG::Image.from_datastream(stream) if full_size && !PngTransparencyKey16.read(stream)

      if PngDownsampler.supports?(header, width)
        PngDownsampler.new(stream, width, height).decode
      else
        ChunkyPNG::Image.from_datastream(stream).resample_nearest_neighbor!(width, height)
      end
    end
  end
end
