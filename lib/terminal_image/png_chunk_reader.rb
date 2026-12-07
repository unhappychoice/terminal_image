# frozen_string_literal: true

require 'chunky_png'
require 'zlib'

module TerminalImage
  class PngChunkReader
    TEXT_CHUNK_TYPES = %w[tEXt zTXt iTXt].freeze
    IDAT_BLOCK_SIZE = 16_384

    def initialize(io)
      @io = io
    end

    def each_metadata_chunk(&)
      yield read_ihdr
      each_remaining_chunk(&)
    end

    def each_idat_block(&)
      return unless @first_idat

      # Replay chunk headers without retaining payloads or per-chunk offsets.
      position = @io.pos
      @io.seek(@first_idat)
      while @io.pos < @end_of_idat
        length, type = read_header
        type == 'IDAT' ? read_idat(length, &) : skip_chunk(length)
      end
      @io.seek(position)
    end

    private

    def each_remaining_chunk
      loop do
        length, type = read_header
        case type
        when 'IHDR' then raise ChunkyPNG::ExpectationFailed, 'Duplicate IHDR chunk'
        when 'IDAT' then skip_idat(length)
        when 'IEND' then return yield read_chunk(length, type)
        when *TEXT_CHUNK_TYPES then skip_chunk(length)
        else yield read_chunk(length, type)
        end
      end
    end

    def read_ihdr
      length, type = read_header
      raise ChunkyPNG::ExpectationFailed, 'IHDR must be the first PNG chunk' unless type == 'IHDR'

      read_chunk(length, type)
    end

    def read_header
      ChunkyPNG::Chunk.read_bytes(@io, 8).unpack('Na4')
    end

    def skip_idat(length)
      @first_idat ||= @io.pos - 8
      skip_chunk(length)
      @end_of_idat = @io.pos
    end

    def skip_chunk(length)
      @io.seek(length + 4, IO::SEEK_CUR)
    end

    def read_chunk(length, type)
      content = ChunkyPNG::Chunk.read_bytes(@io, length)
      crc = ChunkyPNG::Chunk.read_bytes(@io, 4).unpack1('N')
      ChunkyPNG::Chunk.verify_crc!(type, content, crc)
      ChunkyPNG::Chunk::CHUNK_TYPES.fetch(type, ChunkyPNG::Chunk::Generic).read(type, content)
    rescue ChunkyPNG::ExpectationFailed
      raise ChunkyPNG::ExpectationFailed, "Couldn't read #{length + 4} bytes from PNG chunk #{type}."
    end

    def read_idat(remaining)
      crc = Zlib.crc32('IDAT')
      while remaining.positive?
        block = ChunkyPNG::Chunk.read_bytes(@io, [remaining, IDAT_BLOCK_SIZE].min)
        remaining -= block.bytesize
        crc = Zlib.crc32(block, crc)
        yield block
      end
      expected = ChunkyPNG::Chunk.read_bytes(@io, 4).unpack1('N')
      raise ChunkyPNG::CRCMismatch, 'CRC mismatch for IDAT chunk' unless crc == expected
    end
  end

  private_constant :PngChunkReader
end
