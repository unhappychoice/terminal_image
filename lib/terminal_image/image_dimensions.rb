# frozen_string_literal: true

require 'fastimage'

module TerminalImage
  module ImageDimensions
    def self.probe(file)
      file.rewind if file.respond_to?(:rewind)
      width, height = FastImage.size(file)
      return [width, height] if width&.positive? && height&.positive?

      error = block_given? ? yield : UnsupportedFormat
      raise error, 'Could not determine image dimensions'
    end
  end

  private_constant :ImageDimensions
end
