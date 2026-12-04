# frozen_string_literal: true

require 'base64'
require 'stringio'

module TerminalImage
  module InlinePayload
    def self.encode(file)
      data = StringIO.new(''.b)
      IO.copy_stream(file, data)
      Base64.strict_encode64(data.string)
    end
  end
end
