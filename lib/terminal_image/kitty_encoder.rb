# frozen_string_literal: true

require 'base64'
require 'fastimage'
require 'stringio'
require 'terminal_image/bounded_png_datastream'
require 'terminal_image/png_preview_decoder'
require 'terminal_image/preview_size'
require 'terminal_image/raster_limit'

module TerminalImage
  module KittyEncoder
    CHUNK_SIZE = 4096
    RAW_CHUNK_SIZE = CHUNK_SIZE / 4 * 3

    def self.prepare(file, size)
      return [file] unless size

      bounds = PreviewSize.pixel_bounds(size)
      return unless bounds

      dimensions = image_dimensions(file)
      fitted = PreviewSize.fit(*dimensions, *bounds)
      [fitted == dimensions ? file : resized_png(file, fitted, dimensions)]
    end

    def self.show(file, output)
      each_frame(file) { |frame| output.write(frame) }
      output.puts
    end

    def self.encode(file)
      output = +''
      each_frame(file) { |frame| output << frame }
      output
    end

    def self.each_frame(file)
      file.rewind
      metadata = 'a=T,f=100,t=d,q=2,'
      # A length-limited read returns raw bytes even when IO transcoding is enabled.
      while (chunk = file.read(RAW_CHUNK_SIZE))
        more = file.eof? ? 0 : 1
        yield "\e_G#{metadata}m=#{more};#{Base64.strict_encode64(chunk)}\e\\"
        metadata = ''
      end
    end

    def self.image_dimensions(file)
      width, height = FastImage.size(file)
      return [width, height] if width&.positive? && height&.positive?

      raise UnsupportedFormat, 'Could not determine image dimensions'
    end
    private_class_method :image_dimensions

    def self.resized_png(file, fitted, dimensions)
      RasterLimit.check(*dimensions)
      file.rewind
      stream = BoundedPngDatastream.from_io(file)
      StringIO.new(PngPreviewDecoder.decode(stream, *fitted).to_blob)
    end
    private_class_method :resized_png
  end
end
