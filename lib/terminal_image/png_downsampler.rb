# frozen_string_literal: true

require 'chunky_png'
require 'tempfile'

module TerminalImage
  module PngSampling
    MAX_SPARSE_UP_PERCENT = 90
    private_constant :MAX_SPARSE_UP_PERCENT

    def self.columns(source_width, width, height)
      return unless width < source_width
      return indices(source_width, width) if height > 1

      SingleRowColumns.new(source_width, width)
    end

    SingleRowColumns = Data.define(:source_width, :size) do
      include Enumerable

      def each
        size.times { |x| yield PngSampling.source_index(x, source_width, size) }
      end

      def last
        PngSampling.source_index(size - 1, source_width, size)
      end
    end
    private_constant :SingleRowColumns

    def self.indices(source_size, target_size)
      Array.new(target_size) { |target| source_index(target, source_size, target_size) }
    end

    def self.source_index(target, source_size, target_size)
      # Match ChunkyPNG's nearest-neighbor sampling at the center of each output pixel.
      (((2 * target) + 1) * source_size) / (2 * target_size)
    end

    def self.byte_position(column, pixel_size)
      1 + (column * pixel_size)
    end

    def self.packed_byte_position(column, depth)
      1 + ((column * depth) >> 3)
    end

    def self.prefix_size(column, depth, pixel_size)
      return packed_byte_position(column, depth) + 1 if depth < 8

      byte_position(column, pixel_size) + pixel_size
    end

    def self.sparse_byte_positions(columns, depth, pixel_size, byte_count)
      return if depth < 8 && full_packed_byte_coverage?(columns, depth, byte_count)

      positions = depth < 8 ? packed_byte_positions(columns, depth) : BytePositions.new(columns, pixel_size)
      positions if positions.size * 100 <= byte_count * MAX_SPARSE_UP_PERCENT
    end

    BytePositions = Data.define(:columns, :pixel_size) do
      def each
        columns.each do |column|
          start = PngSampling.byte_position(column, pixel_size)
          pixel_size.times { |index| yield start + index }
        end
      end

      def size
        columns.size * pixel_size
      end
    end
    private_constant :BytePositions

    def self.packed_byte_positions(columns, depth)
      columns.each_with_object([]) do |x, positions|
        position = packed_byte_position(x, depth)
        positions << position unless positions.last == position
      end
    end

    def self.full_packed_byte_coverage?(columns, depth, byte_count)
      return false if columns.size < byte_count

      covered = 0
      columns.each do |x|
        position = packed_byte_position(x, depth)
        return false if position > covered + 1

        covered = position
      end
      covered == byte_count
    end
  end
  private_constant :PngSampling

  class PngDownsampler
    ADAM7_MEMORY_BUDGET = 32 * 1024 * 1024
    ARRAY_SLOT_BYTES = 8
    private_constant :ADAM7_MEMORY_BUDGET, :ARRAY_SLOT_BYTES

    def initialize(stream, width, height)
      @stream = stream
      @header = stream.header_chunk
      @width = width
      @height = height
      @interlaced = @header.interlace != ChunkyPNG::INTERLACING_NONE
      @unscaled = width == @header.width && height == @header.height
      @pixel_size = ChunkyPNG::Color.pixel_bytesize(@header.color, @header.depth)
    end

    def decode
      pixels = @interlaced ? decode_adam7 : enum_for(:stream_rows).flat_map(&:itself)
      ChunkyPNG::Canvas.new(@width, @height, pixels)
    end

    def each_row(&emit)
      return enum_for(__method__) unless emit

      return stream_rows(&emit) unless @interlaced

      image = decode
      image.height.times { |y| emit.call(image.row(y)) }
    end

    private

    def pixel_decoder
      @pixel_decoder ||= PngPixelDecoder.build(@stream, @pixel_size)
    end

    def stream_rows(&emit)
      rows = PngRowSampler.new(@header.height, @height)
      PngSampledScanline.new(@stream, @pixel_size).each_pass(@width) do |sampler, pass|
        line_size = pass.line_size
        columns = PngSampling.columns(@header.width, @width, @height)
        sampler.decoder(rows, columns, line_size) do |_, buffer, offset|
          next emit.call(pixel_decoder.decode_sample(buffer, offset, columns)) if columns

          emit.call(pixel_decoder.decode_full_row(buffer, offset, line_size, @width))
        end
      end
    end

    def decode_adam7
      count = @width * @height
      if count * ARRAY_SLOT_BYTES > ADAM7_MEMORY_BUDGET
        raise ImageTooLarge, "Adam7 preview exceeds the #{ADAM7_MEMORY_BUDGET}-byte raster budget"
      end

      pixels = Array.new(count)
      PngSampledScanline.new(@stream, @pixel_size).each_pass(@width) do |sampler, pass|
        pass_decoder(sampler, pass, pixels)
      end
      pixels
    end

    def pass_decoder(sampler, pass, pixels)
      offsets = ChunkyPNG::Canvas.adam7_multiplier_offset(pass.index)
      return decode_full_pass(pixels, offsets, pass) if @unscaled

      sampled_pass_decoder(sampler, pass, pixels, offsets)
    end

    def sampled_pass_decoder(sampler, pass, pixels, (x_shift, x_offset, y_shift, y_offset))
      rows = PngPassRows.new(@header.height, @height, PngPassAxis.new(y_shift, y_offset))
      columns = PngPassColumns.samples(@header.width, @width, PngPassAxis.new(x_shift, x_offset)) if rows.next_row
      return PngScanline.method(:validate_filter) unless columns

      line_size = pass.line_size
      sparse_columns = columns.sources unless columns.full_source?
      sampler.decoder(rows, sparse_columns, line_size, &pass_row_writer(pixels, columns, line_size))
    end

    def decode_full_pass(pixels, (x_shift, x_offset, y_shift, y_offset), pass)
      scanline = PngScanline.new(pass.line_size, @pixel_size)
      write_row = full_pass_row_writer(pixels, x_shift, x_offset)
      lambda do |source, source_offset, y|
        scanline.decode(source, source_offset, y, true) do |buffer, offset|
          row = pixel_decoder.decode_full_row(buffer, offset, pass.line_size, pass.width)
          write_row.call((y << y_shift) + y_offset, row)
        end
      end
    end

    def full_pass_row_writer(pixels, x_shift, x_offset)
      return ->(y, row) { pixels[y * @width, @width] = row } if x_shift.zero? && x_offset.zero?

      lambda do |y, row|
        start = (y * @width) + x_offset
        row.each_with_index { |pixel, x| pixels[start + (x << x_shift)] = pixel }
      end
    end

    def pass_row_writer(pixels, columns, line_size)
      if columns.full_source?
        return lambda do |target, data, offset|
          pixels[target * @width, @width] = pixel_decoder.decode_full_row(data, offset, line_size, @width)
        end
      end

      ->(target, data, offset) { write_sampled_row(pixels, target, data, offset, columns) }
    end

    def write_sampled_row(pixels, row, buffer, offset, columns)
      sample = pixel_decoder.decode_sample(buffer, offset, columns.sources)
      start = row * @width
      return pixels[start, @width] = sample if columns.targets.size == @width

      columns.targets.each_with_index { |x, index| pixels[start + x] = sample[index] }
    end
  end

  class PngSampledScanline
    def initialize(stream, pixel_size)
      @stream = stream
      @pixel_size = pixel_size
    end

    def each_pass(target_width)
      decode_line = nil
      sample_columns = target_width < @stream.header_chunk.width
      @stream.each_scanline(sample_columns:) do |pass, source, offset, y|
        decode_line = yield self, pass if y.zero?
        decode_line.call(source, offset, y)
      end
    ensure
      @scanline = @scanline&.close
    end

    def decoder(rows, columns, line_size)
      @scanline = PngScanline.new(line_size, @pixel_size, @stream.header_chunk.depth, columns)
      lambda do |source, offset, y|
        next PngScanline.validate_filter(source, offset, y) unless @scanline

        target = rows.take_target(y)
        final = rows.next_row.nil?
        @scanline.decode(source, offset, y, !target.nil?, final: final) do |data, start|
          yield target, data, start
          @scanline = @scanline.close if final
        end
      end
    end
  end
  private_constant :PngSampledScanline

  class PngRowSampler
    attr_reader :next_row

    def initialize(source_height, height)
      @source_height = source_height
      @height = height
      @target = -1
      advance
    end

    def take_target(row)
      return unless row == @next_row

      @target.tap { advance }
    end

    private

    def advance
      @next_row = nil
      while (@target += 1) < @height
        source = PngSampling.source_index(@target, @source_height, @height)
        @next_row = row_for(source)
        break if @next_row
      end
    end

    def row_for(source)
      source
    end
  end

  class PngPassAxis
    attr_reader :stride

    def initialize(shift, offset)
      @shift = shift
      @offset = offset
      @stride = 1 << shift
      @mask = @stride - 1
    end

    def pass_index(source)
      source >> @shift if (source & @mask) == @offset
    end
  end
  private_constant :PngPassAxis

  class PngPassRows < PngRowSampler
    def initialize(source_height, target_height, axis)
      @axis = axis
      super(source_height, target_height)
    end

    private

    def row_for(source)
      @axis.pass_index(source)
    end
  end

  PngPassColumns = Data.define(:sources, :targets, :full_source?) do
    def self.samples(width, target_width, axis)
      if axis.stride == 1 && width != target_width
        return new(PngSampling.indices(width, target_width), 0...target_width, false)
      end

      return collect_samples(width, target_width, axis) unless width == target_width * axis.stride

      # Pixel centers coincide with every column of the pass at this offset.
      return unless axis.pass_index(PngSampling.source_index(0, width, target_width))

      new(0...target_width, 0...target_width, true)
    end

    def self.collect_samples(width, target_width, axis)
      sources = []
      targets = []
      target_width.times do |target|
        source = PngSampling.source_index(target, width, target_width)
        column = axis.pass_index(source)
        next unless column

        sources << column
        targets << target
      end
      new(sources, targets, false) unless sources.empty?
    end
    private_class_method :collect_samples
  end
  private_constant :PngPassColumns

  class PngPixelDecoder
    include ChunkyPNG::Canvas::PNGDecoding

    def self.needs_trailing_byte?(pixel_size)
      # Only RGB8 has three bytes per pixel. ChunkyPNG reads four bytes for each RGB triple.
      pixel_size == 3
    end

    def self.build(stream, pixel_size)
      header = stream.header_chunk
      if header.depth == 16 && stream.transparency_chunk &&
         [ChunkyPNG::COLOR_GRAYSCALE, ChunkyPNG::COLOR_TRUECOLOR].include?(header.color)
        return PngTransparencyKey16.new(stream.transparency_chunk.content, pixel_size)
      end

      new(stream, pixel_size)
    end

    def initialize(stream, pixel_size)
      @header = stream.header_chunk
      @pixel_size = pixel_size
      @decoder = decode_png_pixels_from_scanline_method(@header.color, @header.depth)
      @needs_trailing_byte = self.class.needs_trailing_byte?(pixel_size)
      @palette, @transparent_color = transparency(stream)
    end

    def decode_full_row(buffer, offset, line_size, width)
      if @needs_trailing_byte && offset + line_size == buffer.bytesize
        buffer = buffer.byteslice(offset, line_size) << ChunkyPNG::EXTRA_BYTE
        offset = 0
      end
      decode_row_pixels(buffer, offset, width)
    end

    def decode_sample(buffer, offset, columns)
      bits = @header.depth
      sample = bits < 8 ? sample_packed(buffer, offset, bits, columns) : sample_bytes(buffer, offset, columns)
      sample << ChunkyPNG::EXTRA_BYTE if @needs_trailing_byte
      decode_row_pixels(sample, 0, columns.size)
    end

    private

    def decode_row_pixels(buffer, offset, width)
      pixels = send(@decoder, buffer, offset, width, @palette)
      raise ChunkyPNG::ExpectationFailed, 'Invalid PNG palette index' if @palette && pixels.include?(nil)

      pixels.map! { |pixel| pixel == @transparent_color ? ChunkyPNG::Color::TRANSPARENT : pixel } if @transparent_color
      pixels
    end

    def sample_bytes(buffer, offset, columns)
      sample = "\x00".b * (1 + (columns.size * @pixel_size))
      columns.each_with_index do |x, index|
        source = offset + PngSampling.byte_position(x, @pixel_size)
        sample.bytesplice(1 + (index * @pixel_size), @pixel_size, buffer, source, @pixel_size)
      end
      sample
    end

    def sample_packed(buffer, offset, bits, columns)
      sample = "\x00".b * (1 + ChunkyPNG::Color.scanline_bytesize(@header.color, bits, columns.size))
      columns.each_with_index do |column, index|
        write_packed_value(sample, index, bits, packed_value(buffer, offset, column, bits))
      end
      sample
    end

    def packed_value(buffer, offset, column, bits)
      source = offset + PngSampling.packed_byte_position(column, bits)
      shift = 8 - bits - ((column * bits) & 7)
      (buffer.getbyte(source) >> shift) & ((1 << bits) - 1)
    end

    def write_packed_value(sample, index, bits, value)
      position = index * bits
      target = 1 + (position >> 3)
      sample.setbyte(target, sample.getbyte(target) | (value << (8 - bits - (position & 7))))
    end

    def transparency(stream)
      chunk = stream.transparency_chunk
      validate_transparency_samples!(chunk) if chunk
      case @header.color
      when ChunkyPNG::COLOR_INDEXED then [indexed_palette(stream.palette_chunk, chunk), nil]
      when ChunkyPNG::COLOR_TRUECOLOR then [nil, chunk&.truecolor_entry(@header.depth)]
      when ChunkyPNG::COLOR_GRAYSCALE then [nil, chunk&.grayscale_entry(@header.depth)]
      else [nil, nil]
      end
    end

    def validate_transparency_samples!(chunk)
      return unless [ChunkyPNG::COLOR_GRAYSCALE, ChunkyPNG::COLOR_TRUECOLOR].include?(@header.color)

      depth = @header.depth
      maximum = (1 << depth) - 1
      sample = chunk.content.unpack('n*').find { |value| value > maximum }
      return unless sample

      raise ChunkyPNG::ExpectationFailed, "PNG tRNS sample #{sample} exceeds the #{depth}-bit maximum of #{maximum}"
    end

    def indexed_palette(chunk, transparency)
      raise ChunkyPNG::ExpectationFailed, 'Missing PNG palette (PLTE)' unless chunk

      length = chunk.content.bytesize
      unless length.positive? && (length % 3).zero?
        raise ChunkyPNG::ExpectationFailed, "Invalid PNG palette length: #{length}"
      end

      palette = ChunkyPNG::Palette.from_chunks(chunk, transparency)
      raise ChunkyPNG::ExpectationFailed, 'Invalid PNG palette' unless palette&.can_decode?

      palette
    end
  end

  module PngSparseUp
    private

    def decode_up(source, source_offset, row, final)
      return unless @up_replay || start_up_replay

      first = @up_replay.empty?
      return fallback_to_full(row) unless final || @up_replay.retain(source, source_offset)
      return sample_up(source, source_offset, @sample_buffer, 0) unless first
      return sample_up(source, source_offset, @previous_source, @previous_offset) if previous_unfiltered?

      sample_reconstructed_up(source, source_offset, row)
    end

    def sample_reconstructed_up(source, source_offset, row)
      @buffer ||= "\x00".b * PngScanline::Storage.full_buffer_bytes(@line_size, @pixel_size)
      restore_previous_row(row) if @previous_source
      @previous_source = nil
      sample_up(source, source_offset, @buffer, PngScanline::Storage.previous_offset(row, @line_size))
    end

    def sample_up(source, source_offset, previous, offset)
      @sample_positions.each do |position|
        value = source.getbyte(source_offset + position) + previous.getbyte(offset + position)
        @sample_buffer.setbyte(position, value & 0xff)
      end
      @sample_buffer
    end

    def start_up_replay
      return unless @columns

      @sample_positions = sample_byte_positions
      @columns = nil
      return unless @sample_positions

      @sample_buffer = "\x00".b * @line_size
      @up_replay = PngUpReplay.new(@line_size, @source_stride)
    end

    def fallback_to_full(row)
      replay_up_rows(row) unless @up_replay.empty?
      dispose_up_replay
    end

    def dispose_up_replay
      @up_replay&.clear
      @up_replay = @sample_buffer = nil
    end

    def finish_up_run(row, needs_previous:)
      return if !@up_replay || @up_replay.empty?

      replay_up_rows(row) if needs_previous
      @up_replay.clear
    end

    def replay_up_rows(row)
      @up_replay.each_row(row) do |source, offset, y|
        reconstruct(source, offset, y, ChunkyPNG::FILTER_UP)
      end
    end

    def sample_byte_positions
      PngSampling.sparse_byte_positions(@columns, @depth, @pixel_size, @source_stride - 1)
    end
  end
  private_constant :PngSparseUp

  class PngScanline
    include ChunkyPNG::Canvas::PNGDecoding
    include PngSparseUp

    DEFERRED_FILTERS = [ChunkyPNG::FILTER_UP, ChunkyPNG::FILTER_AVERAGE, ChunkyPNG::FILTER_PAETH].freeze
    private_constant :DEFERRED_FILTERS

    module Storage
      def self.required_bytes(line_size, height, pixel_size, sample_columns:)
        # The current row can arrive while the previous and deferred source rows are retained.
        source_bytes = [height, 3].min * line_size
        # A sampled Up row can coexist with both full rows after a different filter.
        sampled_up_bytes = sample_columns && height > 1 ? line_size : 0
        source_bytes + full_buffer_bytes(line_size, pixel_size) + sampled_up_bytes
      end

      def self.full_buffer_bytes(line_size, pixel_size)
        (2 * line_size) + (PngPixelDecoder.needs_trailing_byte?(pixel_size) ? 1 : 0)
      end

      def self.current_offset(row, line_size)
        row.even? ? 0 : line_size
      end

      def self.previous_offset(row, line_size)
        current_offset(row - 1, line_size) unless row.zero?
      end
    end

    def self.validate_filter(source, source_offset, _row)
      filter = source.getbyte(source_offset)

      raise ChunkyPNG::NotSupported, "Unknown filter type: #{filter}!" if filter > ChunkyPNG::FILTER_PAETH
    end

    def initialize(line_size, pixel_size, depth = nil, columns = nil)
      @source_stride = line_size
      @line_size = columns ? PngSampling.prefix_size(columns.last, depth, pixel_size) : line_size
      @pixel_size = pixel_size
      @depth = depth
      @columns = columns
    end

    def decode(source, source_offset, row, sampled, final: false, &)
      filter = effective_filter(source.getbyte(source_offset), row)
      resolve_deferred(filter, row, sampled) if @deferred_source
      if !sampled && DEFERRED_FILTERS.include?(filter)
        @deferred_source = source
        @deferred_offset = source_offset
      elsif (buffer = decode_sparse_up(source, source_offset, row, filter, final:))
        yield buffer, 0 if sampled
      else
        decode_full(source, source_offset, row, filter, sampled, &)
      end
    end

    def close
      dispose_up_replay
    end

    private

    def effective_filter(filter, row)
      row.zero? && filter == ChunkyPNG::FILTER_UP ? ChunkyPNG::FILTER_NONE : filter
    end

    def depends_on_previous?(filter)
      filter > ChunkyPNG::FILTER_SUB
    end

    def resolve_deferred(filter, row, sampled)
      if depends_on_previous?(filter)
        deferred_filter = @deferred_source.getbyte(@deferred_offset)
        sparse = !sampled || filter == ChunkyPNG::FILTER_UP
        unless sparse && decode_sparse_up(@deferred_source, @deferred_offset, row - 1, deferred_filter)
          decode_full(@deferred_source, @deferred_offset, row - 1, deferred_filter, false)
        end
      end
      @deferred_source = nil
    end

    def decode_sparse_up(source, source_offset, row, filter, final: false)
      decode_up(source, source_offset, row, final) if filter == ChunkyPNG::FILTER_UP
    end

    def decode_full(source, source_offset, row, filter, sampled)
      finish_up_run(row, needs_previous: depends_on_previous?(filter))
      if filter.zero? || (filter == ChunkyPNG::FILTER_SUB && !sampled)
        @previous_source = source
        @previous_offset = source_offset
        yield source, source_offset if sampled
        return
      end

      offset = reconstruct(source, source_offset, row, filter)
      yield @buffer, offset if sampled
    end

    def previous_unfiltered?
      @previous_source && @previous_source.getbyte(@previous_offset) != ChunkyPNG::FILTER_SUB
    end

    def reconstruct(source, source_offset, row, filter)
      @buffer ||= "\x00".b * Storage.full_buffer_bytes(@line_size, @pixel_size)
      restore_previous_row(row) if @previous_source && depends_on_previous?(filter)
      @previous_source = nil
      unfilter(source, source_offset, row)
    end

    def restore_previous_row(row)
      return unfilter(@previous_source, @previous_offset, row - 1) unless previous_unfiltered?

      offset = Storage.previous_offset(row, @line_size)
      @buffer.bytesplice(offset, @line_size, @previous_source, @previous_offset, @line_size)
    end

    def unfilter(source, source_offset, row)
      offset = Storage.current_offset(row, @line_size)
      previous = Storage.previous_offset(row, @line_size)
      @buffer.bytesplice(offset, @line_size, source, source_offset, @line_size)
      decode_png_str_scanline(@buffer, offset, previous, @line_size - 1, @pixel_size)
      offset
    end
  end

  class PngUpReplay
    BYTE_LIMIT = 1024 * 1024
    BATCH_SIZE = 16 * 1024
    private_constant :BYTE_LIMIT, :BATCH_SIZE

    def initialize(line_size, source_stride = line_size)
      @source_stride = source_stride
      @line_size = line_size
      @blocks = []
      @bytes = 0
      @count = 0
    end

    def retain(source, offset)
      if @file || !fits?(source)
        return false unless @file || spill
        return false unless append(@file, source, offset)
      else
        retain_in_memory(source, offset)
      end
      @count += 1
      true
    rescue SystemCallError, IOError, ArgumentError
      false
    end

    def empty?
      @count.zero?
    end

    def clear
      @file&.close!
      @file = @pending = @write_failed = nil
      @blocks.clear
      @bytes = 0
      @count = 0
    end

    def each_row(next_row, &)
      row = next_row - @count
      return each_spilled_row(row, &) if @file

      @blocks.each do |source, first, last|
        first.step(last, @source_stride) do |offset|
          yield source, offset, row
          row += 1
        end
      end
    end

    private

    def append(file, source, offset)
      return file.write(source.byteslice(offset, @line_size)) if @line_size >= BATCH_SIZE
      return false if @pending.bytesize + @line_size > BATCH_SIZE && !flush_pending(file)

      @pending.bytesplice(@pending.bytesize, 0, source, offset, @line_size)
    end

    def flush_pending(file)
      return true if @pending.empty?

      file.write(@pending)
      @pending.clear
    rescue SystemCallError, IOError, ArgumentError
      @write_failed = true
      false
    end

    def each_spilled_row(first_row, &)
      flush_pending(@file) unless @write_failed
      # Ignore any partial write and replay the entire failed batch from memory.
      pending_rows = @pending.bytesize / @line_size
      written = @count - pending_rows
      each_written_row(first_row, written, &)
      pending_rows.times { |index| yield @pending, index * @line_size, first_row + written + index }
    end

    def each_written_row(first_row, written)
      @file.rewind
      batch_rows = [BATCH_SIZE / @line_size, 1].max
      0.step(written - 1, batch_rows) do |start|
        rows = [batch_rows, written - start].min
        buffer = @file.read(rows * @line_size)
        rows.times { |index| yield buffer, index * @line_size, first_row + start + index }
      end
    end

    def fits?(source)
      # A retained row keeps its entire inflate buffer alive.
      @blocks.last&.first.equal?(source) || @bytes + source.bytesize <= BYTE_LIMIT
    end

    def retain_in_memory(source, offset)
      last = @blocks.last
      if last && last[0].equal?(source)
        last[2] = offset
      else
        @blocks << [source, offset, offset]
        @bytes += source.bytesize
      end
    end

    def spill
      file = Tempfile.new(binmode: true)
      # Keep the original blocks available until every prefix has been copied.
      file.sync = true
      @pending = ''.b
      each_row(@count) { |source, offset| return false unless append(file, source, offset) }
      @file = file
      @blocks.clear
      @bytes = 0
      true
    ensure
      file&.close! unless @file
    end
  end

  class PngTransparencyKey16
    def initialize(key, pixel_size)
      @key = key.bytes if key.bytesize == pixel_size
      @pixel_size = pixel_size
    end

    def decode_full_row(buffer, offset, _line_size, width)
      decode_sample(buffer, offset, 0...width)
    end

    def decode_sample(buffer, offset, columns)
      columns.map { |x| decode_pixel(buffer, offset + PngSampling.byte_position(x, @pixel_size)) }
    end

    private

    def decode_pixel(buffer, offset)
      return ChunkyPNG::Color::TRANSPARENT if transparent?(buffer, offset)

      red = buffer.getbyte(offset)
      return ChunkyPNG::Color.grayscale(red) if @pixel_size == 2

      ChunkyPNG::Color.rgb(red, buffer.getbyte(offset + 2), buffer.getbyte(offset + 4))
    end

    def transparent?(buffer, offset)
      return false unless @key

      index = 0
      while index < @pixel_size
        return false unless buffer.getbyte(offset + index) == @key[index]

        index += 1
      end
      true
    end
  end

  private_constant :PngRowSampler, :PngPassRows, :PngPixelDecoder, :PngScanline, :PngUpReplay, :PngTransparencyKey16
end
