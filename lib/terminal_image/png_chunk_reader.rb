# frozen_string_literal: true

require 'chunky_png'
require 'zlib'

module TerminalImage
  class PngChunkReader
    TEXT_CHUNK_TYPES = %w[tEXt zTXt iTXt].freeze
    BLOCK_SIZE = 16_384
    METADATA_MAX_LENGTHS = { 'IHDR' => 13, 'PLTE' => 768, 'tRNS' => 256, 'IEND' => 0 }.freeze

    FORBIDDEN_COLOR_TYPES = {
      'PLTE' => [ChunkyPNG::COLOR_GRAYSCALE, ChunkyPNG::COLOR_GRAYSCALE_ALPHA],
      'tRNS' => [ChunkyPNG::COLOR_GRAYSCALE_ALPHA, ChunkyPNG::COLOR_TRUECOLOR_ALPHA]
    }.freeze

    def initialize(io)
      @io = io
    end

    def each_metadata_chunk(&)
      @header = read_ihdr
      @seen = {}
      yield @header
      loop do
        length, type = read_header
        process_chunk(length, type, &)
        break if type == 'IEND'
      end
      raise Zlib::BufError, 'Missing PNG image data' unless @has_image_data
    end

    def each_idat_block(&)
      # Replay chunk headers without retaining payloads or per-chunk offsets.
      position = @io.pos
      @io.seek(@first_idat)
      while @io.pos < @end_of_idat
        length, type = read_header
        type == 'IDAT' ? read_blocks(length, type, &) : skip_chunk(length)
      end
      @io.seek(position)
    end

    private

    def process_chunk(length, type)
      case type
      when 'IHDR' then raise ChunkyPNG::ExpectationFailed, 'Duplicate IHDR chunk'
      when 'IDAT' then skip_idat(length)
      when *TEXT_CHUNK_TYPES then skip_chunk(length)
      when 'PLTE', 'tRNS', 'IEND'
        validate_metadata!(type) unless type == 'IEND'
        yield read_chunk(length, type)
      else discard_ancillary_chunk(length, type)
      end
    end

    def validate_metadata!(type)
      raise ChunkyPNG::ExpectationFailed, "#{type} must precede IDAT" if @first_idat
      raise ChunkyPNG::ExpectationFailed, "Duplicate #{type} chunk" if @seen[type]
      if FORBIDDEN_COLOR_TYPES.fetch(type).include?(@header.color)
        raise ChunkyPNG::ExpectationFailed, "PNG chunk #{type} is forbidden for color type #{@header.color}"
      end
      if type == 'tRNS' && @header.color == ChunkyPNG::COLOR_INDEXED && !@seen['PLTE']
        raise ChunkyPNG::ExpectationFailed, 'tRNS must follow PLTE for indexed PNGs'
      end

      @seen[type] = true
    end

    def read_ihdr
      length, type = read_header
      raise ChunkyPNG::ExpectationFailed, 'IHDR must be the first PNG chunk' unless type == 'IHDR'

      expected = METADATA_MAX_LENGTHS.fetch(type)
      unless length == expected
        raise ChunkyPNG::ExpectationFailed, "Invalid IHDR length: expected #{expected} bytes, got #{length}"
      end

      read_chunk(length, type)
    end

    def read_header
      ChunkyPNG::Chunk.read_bytes(@io, 8).unpack('Na4')
    end

    def skip_idat(length)
      @has_image_data ||= length.positive?
      @first_idat ||= @io.pos - 8
      skip_chunk(length)
      @end_of_idat = @io.pos
    end

    def skip_chunk(length)
      @io.seek(length + 4, IO::SEEK_CUR)
    end

    def read_chunk(length, type)
      if length > METADATA_MAX_LENGTHS.fetch(type)
        raise ChunkyPNG::ExpectationFailed, "Invalid PNG chunk length for #{type}"
      end

      content = ChunkyPNG::Chunk.read_bytes(@io, length)
      crc = ChunkyPNG::Chunk.read_bytes(@io, 4).unpack1('N')
      ChunkyPNG::Chunk.verify_crc!(type, content, crc)
      ChunkyPNG::Chunk::CHUNK_TYPES.fetch(type).read(type, content)
    rescue ChunkyPNG::ExpectationFailed
      raise ChunkyPNG::ExpectationFailed, "Couldn't read #{length + 4} bytes from PNG chunk #{type}."
    end

    def discard_ancillary_chunk(length, type)
      raise ChunkyPNG::NotSupported, "Unknown critical PNG chunk #{type}" if type.getbyte(0).nobits?(0x20)

      read_blocks(length, type)
    end

    def read_blocks(remaining, type)
      crc = Zlib.crc32(type)
      while remaining.positive?
        block = ChunkyPNG::Chunk.read_bytes(@io, [remaining, BLOCK_SIZE].min)
        remaining -= block.bytesize
        crc = Zlib.crc32(block, crc)
        yield block if block_given?
      end
      expected = ChunkyPNG::Chunk.read_bytes(@io, 4).unpack1('N')
      raise ChunkyPNG::CRCMismatch, "CRC mismatch for #{type} chunk" unless crc == expected
    end
  end

  private_constant :PngChunkReader
end
