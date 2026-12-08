# frozen_string_literal: true

require 'io/console'

module TerminalImage
  module PreviewSize
    # IO#winsize exposes the row and column counts only.
    WINSIZE_REQUEST = case RUBY_PLATFORM
                      when /linux/ then 0x5413
                      when /darwin|bsd/ then 0x40087468
                      end

    def self.pixel_bounds(size)
      cells = cell_pixels
      size.zip(cells).map { |count, pixels| count * pixels } if cells
    end

    def self.validate(size)
      return if size.nil?
      return if size.is_a?(Array) && size.size == 2 && size.all? { |value| value.is_a?(Integer) && value.positive? }

      raise ArgumentError, 'size must be [columns, rows] with two positive integers'
    end

    def self.fit(width, height, max_width, max_height)
      return [width, height] unless width.positive? && height.positive?

      scale = [1, Rational(max_width, width), (Rational(max_height, height) if max_height)].compact.min
      [[(width * scale).round, 1].max, [(height * scale).round, 1].max]
    end

    def self.resize_png(stream, width, height)
      if PngDownsampler.supports?(stream.header_chunk, width)
        PngDownsampler.new(stream, width, height).decode
      else
        ChunkyPNG::Image.from_datastream(stream).resample_nearest_neighbor!(width, height)
      end
    end

    def self.cell_pixels
      rows, columns, width, height = window_size
      return unless rows&.positive? && columns.positive?

      pixels = [width / columns, height / rows]
      pixels if pixels.all?(&:positive?)
    end

    def self.window_size
      return unless WINSIZE_REQUEST && (console = IO.console)

      buffer = [0, 0, 0, 0].pack('S4')
      console.ioctl(WINSIZE_REQUEST, buffer)
      buffer.unpack('S4')
    rescue IOError, SystemCallError, NotImplementedError
      nil
    end
    private_class_method :window_size
  end
end
