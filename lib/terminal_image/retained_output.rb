# frozen_string_literal: true

module TerminalImage
  module RetainedOutput
    MAX_BYTES = 10 * 1024 * 1024

    def self.check(format, bytes)
      return bytes if bytes <= MAX_BYTES

      raise ImageTooLarge, "#{format} output exceeds the #{MAX_BYTES} byte limit"
    end

    def self.append(format, output, chunk)
      check(format, output.bytesize + chunk.bytesize)
      output << chunk
    end
  end

  private_constant :RetainedOutput
end
