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
      each_inflated_block(scanline_passes) { |chunk| data << chunk }
      data
    end

    def each_scanline(&block)
      pending = scanline_passes
      buffer = ''.b
      row = 0
      each_inflated_block(pending) { |output| row = consume_scanlines(buffer << output, pending, row, &block) }
      raise ChunkyPNG::ExpectationFailed, 'Invalid stream length!' unless pending.empty?
    end

    private

    def each_inflated_block(passes)
      limit = passes.sum { |_, line_size, height| line_size * height }
      bytes = 0
      inflate_chunks do |chunk|
        bytes += chunk.bytesize
        raise ImageTooLarge, "PNG scanlines exceed #{limit} bytes" if bytes > limit

        yield chunk
      end
    end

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

    def pass_sizes(header)
      case header.interlace
      when ChunkyPNG::INTERLACING_NONE then [[header.width, header.height]]
      when ChunkyPNG::INTERLACING_ADAM7 then ChunkyPNG::Canvas.adam7_pass_sizes(header.width, header.height)
      else raise ChunkyPNG::NotSupported, "Invalid PNG interlace method: #{header.interlace}"
      end
    end

    def scanline_passes
      header = header_chunk
      AnsiEncoder.ensure_within_pixel_limit(header.width, header.height)
      depth = header.depth
      raise ChunkyPNG::NotSupported, "Unsupported bit depth: #{depth}" unless [1, 2, 4, 8, 16].include?(depth)

      pass_sizes(header).filter_map.with_index do |(width, height), pass|
        next if width.zero? || height.zero?

        [pass, 1 + ChunkyPNG::Color.scanline_bytesize(header.color, depth, width), height]
      end
    end

    def consume_scanlines(buffer, pending, row)
      while (entry = pending.first)
        pass, line_size, height = entry
        count = [buffer.bytesize / line_size, height - row].min
        count.times { |index| yield pass, buffer.byteslice(index * line_size, line_size), row + index }
        buffer.slice!(0, count * line_size)
        return row + count if row + count < height

        pending.shift
        row = 0
      end
      row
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
