# frozen_string_literal: true

require 'terminal_image/version'
require 'terminal_image/ansi_encoder'
require 'terminal_image/iterm2_encoder'
require 'terminal_image/kitty_encoder'
require 'terminal_image/png_converter'
require 'terminal_image/renderer'
require 'terminal_image/url_download'
require 'fastimage'
require 'tempfile'

module TerminalImage
  extend Renderer

  DEFAULT_DOWNLOAD_TIMEOUT = 30

  class UnsupportedTerminal < StandardError; end
  class UnsupportedFormat < UnsupportedTerminal; end
  class ConversionTimeout < UnsupportedFormat; end
  class ImageTooLarge < UnsupportedTerminal; end
  class ConversionError < StandardError; end

  class << self
    def show_url(url, sixel: nil, size: nil, download_timeout: DEFAULT_DOWNLOAD_TIMEOUT)
      PreviewSize.validate(size)
      with_downloaded_image(url, download_timeout) { |file| show(file, sixel: sixel, size: size) }
    end

    def show(file, sixel: nil, size: nil)
      with_preview(file, sixel: sixel, size: size) do |source, encoder, *arguments|
        next show_ansi(source, *arguments) if encoder == :encode_for_ansi
        next Iterm2Encoder.show(source, $stdout, *arguments) if encoder == :encode_for_iterm2
        next puts send(encoder, source, *arguments) unless encoder == :encode_for_kitty

        KittyEncoder.each_frame(source) { |frame| $stdout.write(frame) }
        puts
      end
    end

    def encode_url(url, sixel: nil, size: nil, download_timeout: DEFAULT_DOWNLOAD_TIMEOUT)
      PreviewSize.validate(size)
      with_downloaded_image(url, download_timeout) { |file| encode(file, sixel: sixel, size: size) }
    end

    def encode(file, sixel: nil, size: nil)
      with_preview(file, sixel: sixel, size: size) { |source, encoder, *arguments| send(encoder, source, *arguments) }
    end

    private

    def with_downloaded_image(url, download_timeout)
      Tempfile.create do |file|
        file.binmode
        URLDownload.write(url, file, timeout: download_timeout)
        file.flush
        file.rewind
        yield file
      end
    end
  end
end
