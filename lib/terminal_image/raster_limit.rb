# frozen_string_literal: true

module TerminalImage
  module RasterLimit
    MAX_PIXELS = 50_000_000

    def self.check(width, height)
      return if width.to_i * height.to_i <= MAX_PIXELS

      raise ImageTooLarge, "#{width}x#{height} exceeds the #{MAX_PIXELS} pixel limit for local raster processing"
    end
  end

  private_constant :RasterLimit
end
