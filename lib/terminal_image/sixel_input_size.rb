# frozen_string_literal: true

require 'chunky_png'
require 'fastimage'
require 'terminal_image/image_dimensions'
require 'terminal_image/pnm_header'
require 'terminal_image/raster_limit'

module TerminalImage
  module SixelInputSize
    Source = Data.define(:dimensions, :header)
    Metadata = Data.define(:dimensions, :header_size, :spaced)
    PIC_HEADER_SIZE = 104
    DCS_PREFIXES = ["\eP".b, "\x90".b].freeze
    BLOCK_SIZE = 16 * 1024
    HEADER_COMMAND = /[^0-9;\s]/
    private_constant :Source, :PIC_HEADER_SIZE, :DCS_PREFIXES, :BLOCK_SIZE, :HEADER_COMMAND

    module Inspection
      def probe(file, preview: nil, require_dimensions: false)
        position = file.pos
        source = detect_source(file, preview)
        source = Source.new(ImageDimensions.probe(file), nil) if require_dimensions && !source.dimensions
        RasterLimit.check(*source.dimensions) if source.dimensions
        source
      ensure
        file.pos = position if position
      end

      def hdr_dimensions(file)
        file.rewind
        return unless hdr_format?(file)

        resolution = file.gets("\n", BLOCK_SIZE)&.match(/\A-Y[ \t]+(\d{1,10})[ \t]+\+X[ \t]+(\d{1,10})\n/)
        return unless resolution

        height, width = resolution.captures.map(&:to_i)
        [width, height] if width.positive? && height.positive?
      end

      private

      def hdr_format?(file)
        found = false
        continuation = false
        while (part = file.gets("\n", BLOCK_SIZE))
          unless continuation
            return found if part == "\n"

            found ||= part.chomp == 'FORMAT=32-bit_rle_rgbe'
          end
          continuation = !part.end_with?("\n")
        end
        false
      end

      def detect_source(file, preview)
        header = PNMHeader.read(file)
        return Source.new(header.dimensions, header) if header

        dimensions = signature_dimensions(file, preview)
        return Source.new(dimensions, nil) if dimensions

        header = read(file)
        Source.new(header&.dimensions || tga_dimensions(file), header)
      end

      def signature_dimensions(file, preview)
        dimensions = header_dimensions(file)
        return dimensions if dimensions&.all?(&:positive?)

        file.rewind
        type = preview ? preview.type : FastImage.type(file)
        fast_image_dimensions(file) if %i[jpeg bmp psd].include?(type)
      end

      def fast_image_dimensions(file)
        file.rewind
        image = FastImage.new(file)
        dimensions = ImageDimensions.validate(image.size)

        # img2sixel renders JPEGs in stored raster order.
        image.type == :jpeg && image.orientation >= 5 ? dimensions.reverse : dimensions
      end
    end
    private_constant :Inspection
    extend Inspection

    def self.header_dimensions(file)
      file.rewind
      header = file.read(PIC_HEADER_SIZE).to_s.b
      return ImageDimensions.validate(hdr_dimensions(file)) if header.start_with?("#?RADIANCE\n", "#?RGBE\n")
      return if header.bytesize < 10
      return header.unpack('v2', offset: 6) if header.start_with?('GIF87a', 'GIF89a')
      return extended_bmp_dimensions(header) if header.start_with?('BM')
      return header.unpack('n2', offset: 92) if softimage_pic_header?(header)

      png_dimensions(header)
    end

    def self.extended_bmp_dimensions(header)
      return if header.bytesize < 26

      dib_size, width, height = header.unpack('Vl<2', offset: 14)
      [width, height.abs] if [108, 124].include?(dib_size)
    end
    private_class_method :extended_bmp_dimensions

    def self.png_dimensions(header)
      return unless header.bytesize >= 24 && header.start_with?(ChunkyPNG::Datastream::SIGNATURE)
      return unless header.byteslice(12, 4) == 'IHDR'

      header.unpack('NN', offset: 16)
    end
    private_class_method :png_dimensions

    def self.softimage_pic_header?(header)
      header.bytesize == PIC_HEADER_SIZE && header.start_with?("\x53\x80\xf6\x34".b) &&
        header.byteslice(88, 4) == 'PICT'
    end
    private_class_method :softimage_pic_header?

    def self.read(file)
      header_size, spaced, raster = sixel_header(file)
      return unless header_size

      Metadata.new(raster_dimensions(file, raster), header_size, spaced)
    end

    def self.raster_dimensions(file, buffer)
      raster = SixelRaster.new
      loop do
        terminated = raster.terminated_in?(buffer)
        raster.check_painted_bounds
        break if terminated || !read_block(file, buffer)
      end
      raster.dimensions
    end
    private_class_method :raster_dimensions

    def self.sixel_header(file)
      DCS_PREFIXES.each do |prefix|
        file.rewind
        return read_header_parameters(file, prefix.bytesize) if file.read(prefix.bytesize)&.b == prefix
      end
      nil
    end
    private_class_method :sixel_header

    def self.read_header_parameters(file, size)
      buffer = ''.b
      spaced = false
      while read_block(file, buffer)
        command = buffer.index(HEADER_COMMAND) || buffer.bytesize
        spaced ||= buffer.byteslice(0, command).include?(' ')
        size += command
        next if command == buffer.bytesize
        return unless buffer.getbyte(command) == 'q'.ord

        return [size + 1, spaced, buffer.byteslice((command + 1)..)]
      end
    end
    private_class_method :read_header_parameters

    def self.read_block(file, buffer) = file.read(BLOCK_SIZE, buffer) && !buffer.empty?
    private_class_method :read_block

    def self.tga_dimensions(file)
      file.rewind
      header = file.read(18)
      return unless header&.bytesize == 18

      color_map, type, palette_depth, width, height, depth = header.unpack('xCCx4Cx4vvC')
      return unless width.positive? && height.positive?
      return unless tga_pixel_format?(color_map, type, palette_depth, depth)

      [width, height]
    end

    def self.tga_pixel_format?(color_map, type, palette_depth, depth)
      case color_map
      when 0 then [2, 3, 10, 11].include?(type) && [8, 15, 16, 24, 32].include?(depth)
      when 1 then [1, 9].include?(type) && [8, 15, 16, 24, 32].include?(palette_depth) && [8, 16].include?(depth)
      end
    end
    private_class_method :tga_pixel_format?

    class SixelRaster
      MAX_PARAMETER = (2**63) - 1
      PARAMETER_STATES = { 0x21 => :repeat, 0x22 => :attributes, 0x23 => :palette }.freeze

      def initialize
        @column = @row = 0
        @width = @height = 1
        @declared_width = @declared_height = 0
        @repeat_count = 1
        @state = :raster
      end

      def terminated_in?(chunk)
        chunk.each_byte do |byte|
          case @state
          when :escape then return true if escape_terminator?(byte)
          when :resume then resume(byte)
          when :raster then measure(byte)
          else consume_parameter(byte)
          end
        end
        false
      end

      # Later attributes can replace declared dimensions, but painted bounds only grow.
      def check_painted_bounds
        RasterLimit.check(@width, @height)
      end

      def dimensions
        [[@width, @declared_width].max, [@height, @declared_height].max]
      end

      private

      def escape_terminator?(byte)
        @state = :resume if byte == 0x50
        [0x5c, 0x9c].include?(byte)
      end

      def resume(byte)
        @state = :raster if byte == 0x71
        @state = :escape if byte == 0x1b
      end

      def measure(byte)
        # Bare 0x9c is ignored while painting, matching libsixel.
        case byte
        when 0x1b then @state = :escape
        when 0x21..0x23 then start_parameter(PARAMETER_STATES.fetch(byte))
        when 0x24 then @column = 0
        when 0x2d then next_band
        when 0x3f..0x7e then measure_run(byte - 0x3f)
        end
      end

      def start_parameter(state)
        @field = @number = @attribute_width = @attribute_height = 0
        @state = state
      end

      def consume_parameter(byte)
        case byte
        when 0x30..0x39
          accumulate_digit(byte - 0x30) if measured_parameter?
        when 0x3b
          return advance_field if @state == :attributes
          return if @state == :palette

          finish_parameter(byte)
        else finish_parameter(byte)
        end
      end

      def measured_parameter?
        @state == :repeat || (@state == :attributes && (2..3).cover?(@field))
      end

      def accumulate_digit(digit)
        # Bound numeric state even when malformed parameters span many chunks.
        return if @number == MAX_PARAMETER

        @number = [(@number * 10) + digit, MAX_PARAMETER].min
      end

      def advance_field
        record_attribute
        @field += 1 if @field < 4
        @number = 0
      end

      def record_attribute
        @attribute_width = @number if @field == 2
        @attribute_height = @number if @field == 3
      end

      def finish_parameter(byte)
        # ESC and EOF discard pending raster attributes and repeats.
        apply_parameter unless byte == 0x1b
        @state = :raster
        measure(byte)
      end

      def apply_parameter
        case @state
        when :attributes
          record_attribute
          @declared_width = @attribute_width if @attribute_width.positive?
          @declared_height = @attribute_height if @attribute_height.positive?
        when :repeat then @repeat_count = [@number, 1].max
        end
      end

      def next_band
        @column = 0
        @row += 6
      end

      def measure_run(pixels)
        @column += @repeat_count
        @repeat_count = 1
        # Blank columns advance the cursor without extending the painted bounds.
        return if pixels.zero?

        @width = [@width, @column].max
        @height = [@height, @row + pixels.bit_length].max
      end
    end
    private_constant :SixelRaster
  end
end
