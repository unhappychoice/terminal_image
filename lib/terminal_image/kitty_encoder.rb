# frozen_string_literal: true

require 'terminal_image/inline_payload'

module TerminalImage
  module KittyEncoder
    CHUNK_SIZE = 4096

    def self.encode(file)
      file.rewind
      chunks = InlinePayload.encode(file).scan(/.{1,#{CHUNK_SIZE}}/)
      chunks.map.with_index do |chunk, index|
        metadata = index.zero? ? 'a=T,f=100,t=d,q=2,' : ''
        more = index == chunks.length - 1 ? 0 : 1
        "\e_G#{metadata}m=#{more};#{chunk}\e\\"
      end.join
    end
  end
end
