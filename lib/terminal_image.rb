# frozen_string_literal: true

require 'terminal_image/version'
require 'terminal_image/ansi_encoder'
require 'terminal_image/kitty_encoder'
require 'terminal_image/png_converter'
require 'base64'
require 'English'
require 'fastimage'
require 'open-uri'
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
      render(file, $stdout) { KittyEncoder.each_frame(file) { |frame| $stdout.write(frame) } }
    end

    def encode_url(url)
      with_downloaded_image(url) { |file| TerminalImage.encode(file) }
    end

    def encode(file)
      render(file) { KittyEncoder.encode(file) }
    end

    private

    def render(file, destination = nil)
      if ENV.fetch('TERM_PROGRAM', nil) == 'iTerm.app'
        encoded = encode_for_iterm2(file)
      elsif direct_kitty? && FastImage.type(file) == :png
        encoded = yield
      elsif (executable = which('img2sixel'))
        return render_sixel(file, executable, destination)
      else
        encoded = encode_for_ansi(file)
      end
      destination ? destination.puts(encoded) : encoded
    end

    def render_sixel(file, executable, destination)
      Tempfile.create do |error|
        result = IO.popen([[executable, 'img2sixel']], 'rb', in: file.path, err: error) do |output|
          destination ? write_sixel(output, destination) : (output.read unless output.eof?)
        end
        unless (status = $CHILD_STATUS).success? && !result.nil?
          raise ConversionError, "img2sixel could not convert the image (#{status}): #{File.binread(error.path).strip}"
        end

        destination ? (destination.puts unless result) : result
      end
    end

    def write_sixel(output, destination)
      chunk = String.new
      ends_with_newline = nil
      until output.eof?
        output.readpartial(16 * 1024, chunk)
        destination.write(chunk)
        destination.flush
        ends_with_newline = chunk.end_with?("\n")
      end
      ends_with_newline
    end

    def direct_kitty?
      ENV['TERM'] == 'xterm-kitty' && ENV['TMUX'].to_s.empty? && ENV['STY'].to_s.empty?
    end

    def with_downloaded_image(url)
      Tempfile.create do |file|
        file.binmode
        URI.parse(url).open { |source| IO.copy_stream(source, file) }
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
        executable = which(name)
        next unless executable

        return [name, executable] if PngConverter.validated_image_magick?(name, executable)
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
          return exe if File.executable?(exe) && !File.directory?(exe)
        end
      end
      nil
    end
  end
end
