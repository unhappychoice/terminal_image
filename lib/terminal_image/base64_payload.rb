# frozen_string_literal: true

require 'base64'
require 'stringio'

module TerminalImage
  module Base64Payload
    MAX_OUTPUT_BYTES = 10 * 1024 * 1024

    def self.append(output, chunk)
      check_size(output.bytesize + chunk.bytesize)
      output << chunk
    end

    def self.check_file_size(file)
      return check_raw_size(file.size) if file.is_a?(StringIO)

      stat = file.stat if file.respond_to?(:stat)
      check_raw_size(stat.size) if stat&.file?
    rescue IOError, SystemCallError
      # Incremental checks still enforce the limit when stat is unavailable.
      nil
    end

    def self.check_raw_size(bytes)
      check_size(((bytes + 2) / 3) * 4)
    end

    def self.check_size(bytes)
      return if bytes <= MAX_OUTPUT_BYTES

      raise ImageTooLarge, "Inline image output exceeds the #{MAX_OUTPUT_BYTES} byte limit"
    end
    private_class_method :check_size

    # The read limit must be a multiple of three.
    def self.each_chunk(file, read_limit, check_eof: false)
      pending = ''.b
      # Length-limited reads return raw bytes even when IO transcoding is enabled.
      while (bytes = file.read(read_limit - pending.bytesize))
        pending << bytes
        # Kitty needs to identify the final chunk before writing its frame.
        break if check_eof && file.eof?

        yield Base64.strict_encode64(take_groups(pending)), false if pending.bytesize >= 3
      end
      yield Base64.strict_encode64(pending), true unless pending.empty?
    end

    def self.take_groups(pending)
      pending.slice!(0, pending.bytesize / 3 * 3)
    end
    private_class_method :take_groups
  end
end
