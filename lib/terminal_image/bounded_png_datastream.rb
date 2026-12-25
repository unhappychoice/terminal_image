# frozen_string_literal: true

require 'chunky_png'
require 'zlib'
require 'terminal_image/png_chunk_reader'
require 'terminal_image/png_downsampler'
require 'terminal_image/raster_limit'

module TerminalImage
  class BoundedPngDatastream
    ScanlinePass = Data.define(:index, :width, :height, :line_size)
    SCANLINE_MEMORY_BUDGET = 32 * 1024 * 1024
    private_constant :ScanlinePass, :SCANLINE_MEMORY_BUDGET

    attr_reader :header_chunk, :palette_chunk, :transparency_chunk

    def self.from_io(io)
      ChunkyPNG::Datastream.verify_signature!(io)

      new.tap { |stream| stream.send(:read_chunks, io) }
    end

    def each_scanline(sample_columns:, &block)
      pending = scanline_passes(sample_columns)
      buffer = ''.b
      row = 0
      each_inflated_block(pending) do |output|
        next if pending.empty?

        buffer = buffer.empty? ? output : buffer << output
        next if buffer.bytesize < pending.first.line_size

        # Replace the buffer after yielding rows that a decoder can retain.
        row, buffer = consume_scanlines(buffer, pending, row, &block)
      end
      raise ChunkyPNG::ExpectationFailed, 'Invalid stream length!' unless pending.empty?
    end

    private

    def each_inflated_block(passes)
      limit = passes.sum { |pass| pass.line_size * pass.height }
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
      when 'IHDR'
        validate_header!(chunk)
        @header_chunk = chunk
      when 'PLTE' then @palette_chunk = chunk
      when 'tRNS' then @transparency_chunk = chunk
      end
    end

    def validate_header!(header)
      unless header.width.positive? && header.height.positive?
        raise ChunkyPNG::ExpectationFailed, "Invalid PNG dimensions: #{header.width}x#{header.height}"
      end

      RasterLimit.check(header.width, header.height)
      validate_method!(:compression, header.compression, [ChunkyPNG::COMPRESSION_DEFAULT])
      validate_method!(:filtering, header.filtering, [ChunkyPNG::FILTERING_DEFAULT])
      validate_method!(:interlace, header.interlace, [ChunkyPNG::INTERLACING_NONE, ChunkyPNG::INTERLACING_ADAM7])
    end

    def validate_method!(name, value, supported)
      raise ChunkyPNG::NotSupported, "Invalid PNG #{name} method: #{value}" unless supported.include?(value)
    end

    def pass_sizes(header)
      return [[header.width, header.height]] if header.interlace == ChunkyPNG::INTERLACING_NONE

      ChunkyPNG::Canvas.adam7_pass_sizes(header.width, header.height)
    end

    def scanline_passes(sample_columns)
      header = header_chunk
      depth = header.depth
      raise ChunkyPNG::NotSupported, "Unsupported bit depth: #{depth}" unless [1, 2, 4, 8, 16].include?(depth)

      pass_sizes(header).filter_map.with_index do |(width, height), pass|
        next if width.zero? || height.zero?

        line_size = 1 + ChunkyPNG::Color.scanline_bytesize(header.color, depth, width)
        check_scanline_budget(line_size, height, sample_columns)
        ScanlinePass.new(pass, width, height, line_size)
      end
    end

    def check_scanline_budget(line_size, height, sample_columns)
      # The current row can arrive while both a previous row and a deferred Average or Paeth row are retained.
      source_bytes = [height, 3].min * line_size
      scratch = PngScanline::Storage.reconstruction_bytes(line_size, height, sample_columns:)
      return if source_bytes + scratch <= SCANLINE_MEMORY_BUDGET

      raise ImageTooLarge, "PNG scanline exceeds the #{SCANLINE_MEMORY_BUDGET}-byte decoding budget"
    end

    def consume_scanlines(buffer, pending, row, offset: 0, &)
      while (pass = pending.first)
        count = [(buffer.bytesize - offset) / pass.line_size, pass.height - row].min
        yield_scanlines(buffer, offset, pass, row, count, &)
        offset += count * pass.line_size
        row += count
        return [row, buffer.byteslice(offset..)] if row < pass.height

        pending.shift
        row = 0
      end
      [row, ''.b]
    end

    def yield_scanlines(buffer, offset, pass, row, count)
      count.times { |index| yield pass, buffer, offset + (index * pass.line_size), row + index }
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
