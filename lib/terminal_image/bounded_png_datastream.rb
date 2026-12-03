# frozen_string_literal: true

require 'chunky_png'
require 'zlib'

module TerminalImage
  class BoundedPngDatastream < ChunkyPNG::Datastream
    def imagedata
      data = ''.b
      each_inflated_block { |chunk| data << chunk }
      data
    end

    def each_inflated_block
      limit = image_data_limit
      bytes = 0
      inflate_chunks do |chunk|
        bytes += chunk.bytesize
        raise ImageTooLarge, "PNG scanlines exceed #{limit} bytes" if bytes > limit

        yield chunk
      end
    end

    private

    def image_data_limit
      header = header_chunk
      AnsiEncoder.ensure_within_pixel_limit(header.width, header.height)
      depth = header.depth
      raise ChunkyPNG::NotSupported, "Unsupported bit depth: #{depth}" unless [1, 2, 4, 8, 16].include?(depth)

      pass_sizes(header).sum do |width, height|
        ChunkyPNG::Color.pass_bytesize(header.color, depth, width, height)
      end
    end

    def pass_sizes(header)
      case header.interlace
      when ChunkyPNG::INTERLACING_NONE then [[header.width, header.height]]
      when ChunkyPNG::INTERLACING_ADAM7 then ChunkyPNG::Canvas.adam7_pass_sizes(header.width, header.height)
      else raise ChunkyPNG::NotSupported, "Invalid PNG interlace method: #{header.interlace}"
      end
    end

    def inflate_chunks(&append)
      inflater = Zlib::Inflate.new
      data_chunks.each do |chunk|
        break if inflater.finished?

        inflater.inflate(chunk.content, &append)
      end
      inflater.finish(&append) unless inflater.finished?
    ensure
      inflater&.close
    end
  end

  private_constant :BoundedPngDatastream
end
