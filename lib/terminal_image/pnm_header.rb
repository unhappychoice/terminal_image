# frozen_string_literal: true

require 'strscan'

module TerminalImage
  class PNMHeader
    Format = Data.define(:name, :channels, :raster, :implicit_maximum)
    FORMATS = {
      'P1' => Format.new('PBM', 1, :plain, 1),
      'P2' => Format.new('PGM', 1, :plain, nil),
      'P3' => Format.new('PPM', 3, :plain, nil),
      'P4' => Format.new('PBM', 1, :packed, 1),
      'P5' => Format.new('PGM', 1, :binary, nil),
      'P6' => Format.new('PPM', 3, :binary, nil)
    }.freeze

    Metadata = Struct.new(:dimensions, :maximum, :raster_position, :magic, :original_header) do
      def format_name = format.name
      def channels = format.channels

      def raster
        return format.raster unless format.raster == :binary

        maximum > 255 ? :uint16 : :uint8
      end

      def convert_samples? = %i[packed uint16].include?(raster)
      def rewrite_header? = raster != :plain && original_header != canonical_header(maximum)
      def normalize? = convert_samples? || rewrite_header?
      def normalized_header = canonical_header(raster == :uint16 ? 255 : maximum)

      private

      def format = FORMATS.fetch(magic)

      def canonical_header(value)
        header = "#{magic}\n#{dimensions.join(' ')}\n"
        format.implicit_maximum ? header : "#{header}#{value}\n"
      end
    end
    MAGIC = /(P[1-6])[ \t\r\n\v\f]/
    BINARY_PPM_MAGIC = /(P6)[ \t\r\n\v\f]/
    BLOCK_SIZE = 4096
    WHITESPACE = /[ \t\r\n\v\f]+/
    TOKEN_END = /[ \t\r\n\v\f#]/
    MAX_DIMENSION = (2**31) - 1

    def self.read(file, magic = MAGIC)
      position = file.pos
      file.rewind
      new(file).read(magic)
    ensure
      file.pos = position
    end

    def initialize(file)
      @file = file
      @buffer = StringScanner.new(''.b)
    end

    def read(magic)
      return unless buffered? && @buffer.scan(magic)

      signature = @buffer[1]
      format = FORMATS.fetch(signature)
      dimensions = Array.new(2) { number }
      return unless dimensions.all?

      maximum = format.implicit_maximum || number
      return unless (1..65_535).cover?(maximum)

      offset = raster_position unless format.raster == :plain
      Metadata.new(dimensions, maximum, offset, signature, original_header(offset))
    end

    private

    def original_header(offset)
      # Headers spanning multiple blocks always need normalization.
      @buffer.string.byteslice(0, offset) if offset == @buffer.pos
    end

    def raster_position
      skip_comment unless @buffer.skip(/[ \t\r\n\v\f]/)
      @file.pos - @buffer.rest_size
    end

    def number
      skip_separators
      skip_leading_zeros
      value = 0
      while buffered? && (digit = @buffer.scan(/[0-9]/))
        value = (value * 10) + digit.to_i
        return if value > MAX_DIMENSION
      end
      value if value.positive? && @buffer.match?(TOKEN_END)
    end

    def skip_leading_zeros
      while buffered?
        break unless @buffer.skip(/0+/)
      end
    end

    def skip_separators
      while buffered?
        next if @buffer.skip(WHITESPACE)
        break unless @buffer.skip(/#/)

        skip_comment
      end
    end

    def skip_comment
      while buffered?
        return if @buffer.skip_until(/[\r\n]/)

        @buffer.terminate
      end
    end

    def buffered?
      return true unless @buffer.eos?

      block = @file.read(BLOCK_SIZE)
      return false if block.nil? || block.empty?

      @buffer.string = block.b
      true
    end
  end
  private_constant :PNMHeader
end
