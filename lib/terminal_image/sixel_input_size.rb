# frozen_string_literal: true

require 'strscan'

module TerminalImage
  module SixelInputSize
    DCS_PREFIXES = ["\eP".b, "\x90".b].freeze
    HEADER_PARAMETER_BYTES = [*(9..13), 32, 59, *(48..57)].freeze
    private_constant :DCS_PREFIXES, :HEADER_PARAMETER_BYTES

    def self.sixel_dimensions(file)
      return unless sixel_header(file)

      data = ''.b
      while (chunk = file.read(16 * 1024))
        data << chunk
      end
      SixelRaster.new.dimensions(data)
    end

    def self.sixel_header(file)
      DCS_PREFIXES.each do |prefix|
        file.rewind
        next unless file.read(prefix.bytesize)&.b == prefix

        header = prefix.dup
        while (byte = file.getbyte) && HEADER_PARAMETER_BYTES.include?(byte)
          header << byte
        end
        return header << byte if byte == 'q'.ord
      end
      nil
    end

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
      def initialize
        @column = @row = 0
        @width = @height = 1
        @declared_width = @declared_height = 0
        @repeat_count = 1
      end

      def dimensions(data)
        # libsixel skips bare 0x9c bytes while decoding the raster.
        scanner = StringScanner.new(data)
        while scanner.skip_until(/\e|"[0-9;]*|#[0-9;]*|![0-9]*|[?-~$-]/n)
          command = scanner.matched
          if command == "\e"
            break unless resume_raster?(scanner)
          # libsixel discards pending raster attributes and repeats at ESC or end of input.
          elsif !command.start_with?('"', '!') || ![nil, 0x1b].include?(data.getbyte(scanner.pos))
            measure(command)
          end
        end
        [[@width, @declared_width].max, [@height, @declared_height].max]
      end

      private

      def resume_raster?(scanner)
        # A new DCS resumes painting with the existing cursor and bounds.
        while scanner.skip_until(/[P\\\x9c]/n) && scanner.matched == 'P'
          return false unless scanner.skip_until(/[q\e]/n)
          return true if scanner.matched == 'q'
        end
        false
      end

      def measure(command)
        case command[0]
        when '"' then measure_attributes(command)
        when '#' then nil
        # Only the digits immediately after ! set the count for the next raster character.
        when '!' then @repeat_count = [command.delete_prefix('!').to_i, 1].max
        when '$' then @column = 0
        when '-' then next_band
        else measure_run(command)
        end
      end

      def measure_attributes(command)
        fields = command.delete_prefix('"').split(';', 5)
        width = fields[2].to_i
        height = fields[3].to_i
        @declared_width = width if width.positive?
        @declared_height = height if height.positive?
      end

      def next_band
        @column = 0
        @row += 6
      end

      def measure_run(command)
        @column += @repeat_count
        @repeat_count = 1
        pixels = command.getbyte(-1) - '?'.ord
        # Blank columns advance the cursor without extending the painted bounds.
        return if pixels.zero?

        @width = [@width, @column].max
        @height = [@height, @row + pixels.bit_length].max
      end
    end
    private_constant :SixelRaster
  end
end
