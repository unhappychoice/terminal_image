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
  class ConversionTimeout < UnsupportedFormat; end
  class ImageTooLarge < UnsupportedTerminal; end
  class ConversionError < StandardError; end

  class << self
    def show_url(url, sixel: nil)
      with_downloaded_image(url) { |file| show(file, sixel: sixel) }
    end

    def show(file, sixel: nil)
      with_image_encoder(file, sixel: sixel) do |encoder, *arguments|
        next show_ansi(file) if encoder == :encode_for_ansi
        next puts send(encoder, file, *arguments) unless encoder == :encode_for_kitty

        KittyEncoder.each_frame(file) { |frame| $stdout.write(frame) }
        puts
      end
    end

    def encode_url(url, sixel: nil)
      with_downloaded_image(url) { |file| encode(file, sixel: sixel) }
    end

    def encode(file, sixel: nil)
      with_image_encoder(file, sixel: sixel) { |encoder, *arguments| send(encoder, file, *arguments) }
    end

    private

    def with_image_encoder(file, sixel:)
      return yield :encode_for_ansi if sixel == false
      return yield :encode_for_iterm2 if sixel.nil? && ENV.fetch('TERM_PROGRAM', nil) == 'iTerm.app'
      return yield :encode_for_kitty if sixel.nil? && kitty_png?(file)

      converter = which('img2sixel')
      converter ? yield(:encode_for_libsixel, converter) : yield(:encode_for_ansi)
    end

    def show_ansi(file)
      width = AnsiEncoder.terminal_width
      printed = false
      AnsiEncoder.each_row(png_source(file, width), width: width) do |row|
        puts row
        printed = true
      end
      puts unless printed
    end

    def kitty_png?(file) = direct_kitty? && FastImage.type(file) == :png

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

    def encode_for_kitty(file) = KittyEncoder.encode(file)

    def encode_for_libsixel(file, converter)
      output, error, status = File.open(file.path, 'rb') do |input|
        Open3.capture3([converter, 'img2sixel'], stdin_data: input, binmode: true)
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

      command, executable = image_magick_command
      raise UnsupportedFormat, unsupported_format_message(type) unless command

      AnsiEncoder.ensure_within_pixel_limit(*FastImage.size(file))
      PngConverter.convert(file, command: command, width: width, executable: executable)
    end

    def image_magick_command
      PngConverter::COMMANDS.each do |name|
        executable = which(name) { |candidate| PngConverter.validated_image_magick?(name, candidate) }
        return [name, executable] if executable
      end
      nil
    end

    def unsupported_format_message(type)
      "Install ImageMagick to show #{type || 'non-PNG'} images without iTerm2 or libsixel"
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
