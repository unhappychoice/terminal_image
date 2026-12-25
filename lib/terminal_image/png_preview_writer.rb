# frozen_string_literal: true

require 'tempfile'
require 'zlib'
require 'terminal_image/png_preview_decoder'

module TerminalImage
  module PngPreviewWriter
    def self.spool(stream, width, height)
      file = Tempfile.new(binmode: true)
      file << ChunkyPNG::Datastream::SIGNATURE
      ChunkyPNG::Chunk::Header.new(width:, height:, color: ChunkyPNG::COLOR_TRUECOLOR_ALPHA).write(file)
      compress_rows(stream, width, height) { |data| ChunkyPNG::Chunk::ImageData.new('IDAT', data).write(file) }
      ChunkyPNG::Chunk::End.new.write(file)
      file.rewind
      complete = true
      file
    ensure
      file&.close! unless complete
    end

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
