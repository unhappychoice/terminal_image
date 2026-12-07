# frozen_string_literal: true

require 'io/console'
require 'stringio'
require 'terminal_image/raster_limit'

module TerminalImage
  module PreviewSize
    # IO#winsize exposes the row and column counts only.
    WINSIZE_REQUEST = case RUBY_PLATFORM
                      when /linux/ then 0x5413
                      when /darwin|bsd/ then 0x40087468
                      end

    def self.prepare(file, encoder, arguments, size)
      cells = cell_pixels unless encoder == :encode_for_ansi
      return [file, :encode_for_ansi, size] unless cells

      dimensions = native_dimensions(file, encoder)
      bounds = size.zip(cells).map { |count, pixels| count * pixels }
      fitted = fit(*dimensions, *bounds)
      return [file, encoder, *arguments] if fitted == dimensions && encoder != :encode_for_iterm2
      return [resized_png(file, fitted, dimensions), encoder] if encoder == :encode_for_kitty

      [file, encoder, *arguments, fitted]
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

    def self.native_dimensions(file, encoder)
      return Iterm2Encoder.image_dimensions(file) if encoder == :encode_for_iterm2

      width, height = encoder == :encode_for_libsixel ? sixel_dimensions(file) : FastImage.size(file)
      return [width, height] if width&.positive? && height&.positive?

      raise UnsupportedFormat, 'Could not determine image dimensions'
    end
    private_class_method :native_dimensions

    def self.sixel_dimensions(file)
      position = file.pos
      SixelEncoder.ppm_dimensions(file) || sixel_image_dimensions(file)
    ensure
      file.pos = position if position
    end
    private_class_method :sixel_dimensions

    def self.sixel_image_dimensions(file)
      image = FastImage.new(file)
      dimensions = image.size
      # img2sixel renders JPEGs in stored raster order.
      return dimensions.reverse if dimensions && image.type == :jpeg && image.orientation >= 5

      dimensions
    end
    private_class_method :sixel_image_dimensions

    def self.resized_png(file, fitted, dimensions)
      RasterLimit.check(*dimensions)
      file.rewind
      stream = BoundedPngDatastream.from_io(file)
      StringIO.new(resize_png(stream, *fitted).to_blob)
    end
    private_class_method :resized_png
  end
end
