# frozen_string_literal: true

require 'terminal_image/version'
require 'terminal_image/ansi_encoder'
require 'terminal_image/png_converter'
require 'base64'
require 'fastimage'
require 'open-uri'
require 'tempfile'

module TerminalImage
  class UnsupportedTerminal < StandardError; end
  class UnsupportedFormat < UnsupportedTerminal; end
  class ImageTooLarge < UnsupportedTerminal; end

  IMAGE_MAGICK_VALIDATION_LOCK = Mutex.new
  private_constant :IMAGE_MAGICK_VALIDATION_LOCK

  @image_magick_validations = {}

  class << self
    def show_url(url)
      with_downloaded_image(url) { |file| TerminalImage.show(file) }
    end

    def show(file)
      puts encode(file)
    end

    def encode_url(url)
      with_downloaded_image(url) { |file| TerminalImage.encode(file) }
    end

    def encode(file)
      if ENV.fetch('TERM_PROGRAM', nil) == 'iTerm.app'
        encode_for_iterm2(file)
      elsif which 'img2sixel'
        encode_for_libsixel(file)
      else
        encode_for_ansi(file)
      end
    end

    private

    def with_downloaded_image(url)
      Tempfile.create do |file|
        file.binmode
        URI.parse(url).open { |source| file.write(source.read) }
        file.flush
        file.rewind
        yield file
      end
    end

    def encode_for_iterm2(file)
      width, height = FastImage.size(file)
      "\033]1337;File=inline=1;width=#{width}px;height=#{height}px:#{Base64.strict_encode64(file.read)}\a"
    end

    def encode_for_libsixel(file)
      `img2sixel < #{file.path} 2>/dev/null`
    end

    def encode_for_ansi(file)
      AnsiEncoder.encode(png_source(file))
    end

    def png_source(file)
      type = FastImage.type(file)
      return file if type == :png

      command = image_magick_command
      raise UnsupportedFormat, unsupported_format_message(type) unless command

      AnsiEncoder.ensure_within_pixel_limit(*FastImage.size(file))
      PngConverter.convert(file, command: command)
    end

    def image_magick_command
      PngConverter::COMMANDS.each do |name|
        candidate = which(name)
        next unless candidate

        path = File.expand_path(candidate)
        return path if validated_image_magick?(name, path)
      end
      nil
    end

    def validated_image_magick?(name, path)
      IMAGE_MAGICK_VALIDATION_LOCK.synchronize do
        identity = executable_identity(path)
        cached_identity, valid = @image_magick_validations[name]
        return valid if cached_identity == identity

        valid = PngConverter.image_magick?(path)
        @image_magick_validations[name] = [identity, valid]
        valid
      end
    rescue SystemCallError
      false
    end

    def executable_identity(path)
      stat = File.stat(path)
      [path, stat.dev, stat.ino, stat.size, stat.mtime, stat.ctime]
    end

    def unsupported_format_message(type)
      "Install ImageMagick to show #{type || 'non-PNG'} images without iTerm2 or libsixel"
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
