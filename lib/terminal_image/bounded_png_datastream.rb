# frozen_string_literal: true

require 'chunky_png'
require 'zlib'
require 'terminal_image/png_chunk_reader'
require 'terminal_image/raster_limit'

module TerminalImage
  class BoundedPngDatastream < ChunkyPNG::Datastream
    def self.from_io(io)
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
      each_inflated_block(pending) do |output|
        next if pending.empty?

        buffer = buffer.empty? ? output : buffer << output
        next if buffer.bytesize < pending.first[1]

        # Replace the buffer after yielding rows that a decoder can retain.
        row, buffer = consume_scanlines(buffer, pending, row, &block)
      end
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
      @chunks = PngChunkReader.new(io)
      @chunks.each_metadata_chunk { |chunk| store_chunk(chunk) }
    end

    def store_chunk(chunk)
      case chunk.type
      when 'IHDR' then self.header_chunk = chunk
      when 'PLTE' then self.palette_chunk = chunk
      when 'tRNS' then self.transparency_chunk = chunk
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
      RasterLimit.check(header.width, header.height)
      depth = header.depth
      raise ChunkyPNG::NotSupported, "Unsupported bit depth: #{depth}" unless [1, 2, 4, 8, 16].include?(depth)

      pass_sizes(header).filter_map.with_index do |(width, height), pass|
        next if width.zero? || height.zero?

        [pass, 1 + ChunkyPNG::Color.scanline_bytesize(header.color, depth, width), height]
      end
    end

    def consume_scanlines(buffer, pending, row, offset: 0, &)
      while (entry = pending.first)
        _, line_size, height = entry
        count = [(buffer.bytesize - offset) / line_size, height - row].min
        yield_scanlines(buffer, offset, entry, row, count, &)
        offset += count * line_size
        return [row + count, buffer.byteslice(offset..)] if row + count < height

        pending.shift
        row = 0
      end
      [row, ''.b]
    end

    def yield_scanlines(buffer, offset, (pass, line_size), row, count)
      count.times { |index| yield pass, buffer, offset + (index * line_size), line_size, row + index }
    end

    def inflate_chunks(&append)
      inflater = Zlib::Inflate.new
      @chunks.each_idat_block { |block| inflater.inflate(block, &append) unless inflater.finished? }
      inflater.finish(&append) unless inflater.finished?
    ensure
      inflater&.close
    end
  end

  private_constant :BoundedPngDatastream
end
