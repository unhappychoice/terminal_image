# frozen_string_literal: true

require 'fastimage'

module TerminalImage
  module ImageDimensions
    def self.probe(file, &)
      file.rewind if file.respond_to?(:rewind)
      validate(FastImage.size(file), &)
    end

    def self.validate(dimensions)
      width, height = dimensions
      return [width, height] if width&.positive? && height&.positive?

      error = block_given? ? yield : UnsupportedFormat
      raise error, 'Could not determine image dimensions'
    end
  end

  private_constant :ImageDimensions
end
