# frozen_string_literal: true

require 'base64'

module TerminalImage
  module KittyEncoder
    CHUNK_SIZE = 4096
    RAW_CHUNK_SIZE = CHUNK_SIZE / 4 * 3

    def self.show(file, output)
      each_frame(file) { |frame| output.write(frame) }
      output.puts
    end

    def self.encode(file)
      output = +''
      each_frame(file) { |frame| output << frame }
      output
    end

    def self.each_frame(file)
      file.rewind
      metadata = 'a=T,f=100,t=d,q=2,'
      # A length-limited read returns raw bytes even when IO transcoding is enabled.
      while (chunk = file.read(RAW_CHUNK_SIZE))
        more = file.eof? ? 0 : 1
        yield "\e_G#{metadata}m=#{more};#{Base64.strict_encode64(chunk)}\e\\"
        metadata = ''
      end
    end
  end
end
