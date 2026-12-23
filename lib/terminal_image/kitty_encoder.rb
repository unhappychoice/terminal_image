# frozen_string_literal: true

require 'fastimage'
require 'stringio'
require 'terminal_image/base64_payload'
require 'terminal_image/bounded_png_datastream'
require 'terminal_image/png_preview_decoder'
require 'terminal_image/png_preview_writer'
require 'terminal_image/preview_size'

module TerminalImage
  module KittyEncoder
    CHUNK_SIZE = 4096
    RAW_CHUNK_SIZE = CHUNK_SIZE / 4 * 3

    def self.prepare(file, size)
      return [file] unless size

      bounds = PreviewSize.pixel_bounds(size)
      return unless bounds

      dimensions = image_dimensions(file)
      return [file] if dimensions.zip(bounds).all? { |pixels, limit| pixels <= limit }

      [resized_png(file, bounds)]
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
      Base64Payload.each_chunk(file, RAW_CHUNK_SIZE, check_eof: true) do |payload, final|
        more = final ? 0 : 1
        yield "\e_G#{metadata}m=#{more};#{payload}\e\\"
        metadata = ''
      end
    end

    def self.image_dimensions(file)
      file.rewind
      width, height = FastImage.size(file)
      return [width, height] if width&.positive? && height&.positive?

      raise UnsupportedFormat, 'Could not determine image dimensions'
    end
    private_class_method :image_dimensions

    def self.resized_png(file, bounds)
      file.rewind
      stream = BoundedPngDatastream.from_io(file)
      header = stream.header_chunk
      fitted = PreviewSize.fit(header.width, header.height, *bounds)
      return PngPreviewWriter.spool(stream, *fitted) if header.interlace == ChunkyPNG::INTERLACING_NONE

      StringIO.new(PngPreviewDecoder.decode(stream, *fitted).to_blob)
    end
    private_class_method :resized_png
  end
end
