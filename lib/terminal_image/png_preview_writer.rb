# frozen_string_literal: true

require 'tempfile'
require 'zlib'
require 'terminal_image/png_preview_decoder'

module TerminalImage
  module PngPreviewWriter
    CHUNK_OVERHEAD = 12 # Length, type and CRC
    private_constant :CHUNK_OVERHEAD

    def self.spool(stream, width, height, &)
      file = Tempfile.new(binmode: true)
      write_png(file, stream, width, height, &)
      file.rewind
      complete = true
      file
    ensure
      file&.close! unless complete
    end

    def self.write_png(file, stream, width, height, &check_size)
      file << ChunkyPNG::Datastream::SIGNATURE
      ChunkyPNG::Chunk::Header.new(width:, height:, color: ChunkyPNG::COLOR_TRUECOLOR_ALPHA).write(file)
      compress_rows(stream, width, height) do |data|
        # Include the pending IDAT and the empty IEND chunk.
        check_size&.call(file.pos + data.bytesize + (2 * CHUNK_OVERHEAD))
        ChunkyPNG::Chunk::ImageData.new('IDAT', data).write(file)
      end
      ChunkyPNG::Chunk::End.new.write(file)
    end
    private_class_method :write_png

    def self.compress_rows(stream, width, height, &write_chunk)
      deflater = Zlib::Deflate.new
      PngPreviewDecoder.each_row(stream, width, height) do |row|
        # Filter byte 0 followed by ChunkyPNG's packed RGBA pixels in network order.
        deflater.deflate(row.pack('xN*'), &write_chunk)
      end
      deflater.finish(&write_chunk)
    ensure
      deflater&.close
    end
    private_class_method :compress_rows
  end

  private_constant :PngPreviewWriter
end
