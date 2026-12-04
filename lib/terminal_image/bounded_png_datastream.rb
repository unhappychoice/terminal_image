# frozen_string_literal: true

require 'chunky_png'
require 'zlib'

module TerminalImage
  class BoundedPngDatastream < ChunkyPNG::Datastream
    TEXT_CHUNK_TYPES = %w[tEXt zTXt iTXt].freeze

    def self.from_io(io)
      io.set_encoding(Encoding::BINARY)
      verify_signature!(io)

      new.tap { |stream| stream.send(:read_chunks, io) }
    end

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

    def read_chunks(io)
      until end_chunk
        length, type = ChunkyPNG::Chunk.read_bytes(io, 8).unpack('Na4')
        if TEXT_CHUNK_TYPES.include?(type)
          io.seek(length + 4, IO::SEEK_CUR)
        else
          store_chunk(read_chunk(io, length, type))
        end
      end
    end

    def read_chunk(io, length, type)
      content = ChunkyPNG::Chunk.read_bytes(io, length)
      crc = ChunkyPNG::Chunk.read_bytes(io, 4).unpack1('N')
      ChunkyPNG::Chunk.verify_crc!(type, content, crc)
      ChunkyPNG::Chunk::CHUNK_TYPES.fetch(type, ChunkyPNG::Chunk::Generic).read(type, content)
    rescue ChunkyPNG::ExpectationFailed
      raise ChunkyPNG::ExpectationFailed, "Couldn't read #{length + 4} bytes from PNG chunk #{type}."
    end

    def store_chunk(chunk)
      case chunk.type
      when 'IHDR' then self.header_chunk = chunk
      when 'PLTE' then self.palette_chunk = chunk
      when 'tRNS' then self.transparency_chunk = chunk
      when 'IDAT' then data_chunks << chunk
      when 'pHYs' then self.physical_chunk = chunk
      when 'IEND' then self.end_chunk = chunk
      else other_chunks << chunk
      end
    end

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
