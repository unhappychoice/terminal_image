# frozen_string_literal: true

require 'terminal_image/version'
require 'terminal_image/ansi_encoder'
require 'terminal_image/iterm2_encoder'
require 'terminal_image/kitty_encoder'
require 'terminal_image/png_converter'
require 'terminal_image/url_download'
require 'fastimage'
require 'open3'
require 'tempfile'

module TerminalImage
  class UnsupportedTerminal < StandardError; end
  class UnsupportedFormat < UnsupportedTerminal; end
  class ConversionTimeout < UnsupportedFormat; end
  class ImageTooLarge < UnsupportedTerminal; end
  class ConversionError < StandardError; end

  class << self
    def show_url(url, sixel: nil)
      with_downloaded_image(url) { |file| show(file, sixel: sixel) }
    end

    def show(file, sixel: nil)
      return Iterm2Encoder.show(file, $stdout) if iterm2?(sixel)

      puts render(file, sixel: sixel) { KittyEncoder.each_frame(file) { |frame| $stdout.write(frame) } }
    end

    def encode_url(url, sixel: nil)
      with_downloaded_image(url) { |file| encode(file, sixel: sixel) }
    end

    def encode(file, sixel: nil)
      render(file, sixel: sixel) { KittyEncoder.encode(file) }
    end

    private

    def render(file, sixel:)
      return encode_for_ansi(file) if sixel == false
      return Iterm2Encoder.encode(file) if iterm2?(sixel)
      return yield if sixel.nil? && kitty_png?(file)

      converter = which('img2sixel')
      return encode_for_libsixel(file, converter) if converter

      encode_for_ansi(file)
    end

    def iterm2?(sixel)
      sixel.nil? && ENV.fetch('TERM_PROGRAM', nil) == 'iTerm.app'
    end

    def kitty_png?(file)
      direct_kitty? && FastImage.type(file) == :png
    end

    def direct_kitty?
      ENV['TERM'] == 'xterm-kitty' && ENV['TMUX'].to_s.empty? && ENV['STY'].to_s.empty?
    end

    def with_downloaded_image(url)
      Tempfile.create do |file|
        file.binmode
        URLDownload.write(url, file)
        file.flush
        file.rewind
        yield file
      end
    end

    def encode_for_libsixel(file, converter)
      position = file.pos
      file.rewind
      output, error, status = Open3.capture3([converter, 'img2sixel'], stdin_data: file, binmode: true)
      return output if status.success? && !output.empty?

      raise ConversionError, "img2sixel could not convert the image (#{status}): #{error.strip}"
    ensure
      file.pos = position if position
    end

    def encode_for_ansi(file)
      width = AnsiEncoder.terminal_width
      AnsiEncoder.encode(png_source(file, width), width: width)
    end

    def png_source(file, width)
      type = FastImage.type(file)
      return file if type == :png

      validate_raster(file, type)
      command, executable = image_magick_command
      raise UnsupportedFormat, unsupported_format_message(type) unless command

      PngConverter.convert(file, type: type, command: command, width: width, executable: executable)
    end

    def validate_raster(file, type)
      unless PngConverter::DECODERS.key?(type)
        raise UnsupportedFormat, 'The ANSI fallback supports only PNG, JPEG, GIF, and WebP images'
      end

      width, height = FastImage.size(file)
      raise UnsupportedFormat, 'Could not determine image dimensions' unless width&.positive? && height&.positive?

      AnsiEncoder.ensure_within_pixel_limit(width, height)
    end

    def image_magick_command
      PngConverter::COMMANDS.each do |name|
        executable = which(name) { |candidate| PngConverter.validated_image_magick?(name, candidate) }
        return [name, executable] if executable
      end
      nil
    end

    def unsupported_format_message(type)
      "Install ImageMagick to show #{type} images without iTerm2 or libsixel"
    end

    def which(cmd)
      exts = ENV['PATHEXT'] ? ENV['PATHEXT'].split(';') : ['']
      ENV['PATH'].split(File::PATH_SEPARATOR).each do |path|
        exts.each do |ext|
          exe = File.join(path, "#{cmd}#{ext}")
          next unless executable_file?(exe)

          return exe if !block_given? || yield(exe)
        end
      end
      nil
    end

    def executable_file?(path)
      File.executable?(path) && !File.directory?(path)
    end
  end
end
