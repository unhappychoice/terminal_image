# frozen_string_literal: true

require 'terminal_image/png_downsampler'

module TerminalImage
  module PngPreviewDecoder
    def self.decode(stream, width, height)
      header = stream.header_chunk
      full_size = width == header.width && height == header.height
      if PngDownsampler.supports?(header, width) &&
         (!full_size || header.interlace.zero? || PngTransparencyKey16.read(stream))
        return PngDownsampler.new(stream, width, height).decode
      end

      image = ChunkyPNG::Image.from_datastream(stream)
      full_size ? image : image.resample_nearest_neighbor!(width, height)
    end
  end
end
