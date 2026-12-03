# frozen_string_literal: true

require 'terminal_image/version'
require 'terminal_image/ansi_encoder'
require 'terminal_image/kitty_encoder'
require 'terminal_image/png_converter'
require 'terminal_image/url_download'
require 'base64'
require 'fastimage'
require 'open3'
require 'tempfile'

module TerminalImage
  class UnsupportedTerminal < StandardError; end
  class UnsupportedFormat < UnsupportedTerminal; end
  class ImageTooLarge < UnsupportedTerminal; end
  class ConversionError < StandardError; end

  class << self
    def show_url(url)
      with_downloaded_image(url) { |file| TerminalImage.show(file) }
    end

    def show(file)
      puts render(file) { KittyEncoder.each_frame(file) { |frame| $stdout.write(frame) } }
    end

    def encode_url(url)
      with_downloaded_image(url) { |file| TerminalImage.encode(file) }
    end

    def encode(file)
      render(file) { KittyEncoder.encode(file) }
    end

    private

    def render(file)
      if ENV.fetch('TERM_PROGRAM', nil) == 'iTerm.app'
        encode_for_iterm2(file)
      elsif direct_kitty? && FastImage.type(file) == :png
        yield
      elsif which 'img2sixel'
        encode_for_libsixel(file)
      else
        encode_for_ansi(file)
      end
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

    def encode_for_iterm2(file)
      width, height = FastImage.size(file)
      raise UnsupportedFormat, 'Could not determine image dimensions' unless width && height

      "\033]1337;File=inline=1;width=#{width}px;height=#{height}px:#{Base64.strict_encode64(file.read)}\a"
    end

    def encode_for_libsixel(file)
      output, error, status = File.open(file.path, 'rb') do |input|
        Open3.capture3('img2sixel', stdin_data: input, binmode: true)
      end
      return output if status.success? && !output.empty?

      raise ConversionError, "img2sixel could not convert the image (#{status}): #{error.strip}"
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
        executable = which(name)
        next unless executable

        return [name, executable] if PngConverter.validated_image_magick?(name, executable)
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
          return exe if File.executable?(exe) && !File.directory?(exe)
        end
      end
      nil
    end
  end
end
