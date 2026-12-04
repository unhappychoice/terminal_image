# frozen_string_literal: true

require 'open3'

module TerminalImage
  module Renderer
    private

    def with_preview(file, sixel:, size:)
      PreviewSize.validate(size)
      with_image_encoder(file, sixel: sixel) do |encoder, *arguments|
        next yield(file, encoder, *arguments) unless size

        yield(*PreviewSize.prepare(file, encoder, arguments, size))
      end
    end

    def with_image_encoder(file, sixel:)
      return yield :encode_for_ansi if sixel == false
      return yield :encode_for_iterm2 if sixel.nil? && ENV.fetch('TERM_PROGRAM', nil) == 'iTerm.app'
      return yield :encode_for_kitty if sixel.nil? && kitty_png?(file)

      converter = which('img2sixel')
      converter ? yield(:encode_for_libsixel, converter) : yield(:encode_for_ansi)
    end

    def show_ansi(file, size = nil)
      width, height = ansi_bounds(size)
      printed = false
      AnsiEncoder.each_row(png_source(file, width, height), width: width, height: height) do |row|
        puts row
        printed = true
      end
      puts unless printed
    end

    def kitty_png?(file) = direct_kitty? && FastImage.type(file) == :png

    def direct_kitty?
      ENV['TERM'] == 'xterm-kitty' && ENV['TMUX'].to_s.empty? && ENV['STY'].to_s.empty?
    end

    def encode_for_iterm2(file, *dimensions) = Iterm2Encoder.encode(file, *dimensions)

    def encode_for_kitty(file) = KittyEncoder.encode(file)

    def encode_for_libsixel(file, converter, dimensions = nil)
      position = file.pos
      file.rewind
      sizing = dimensions ? ['-S', '-w', dimensions[0].to_s, '-h', dimensions[1].to_s] : []
      output, error, status = Open3.capture3([converter, 'img2sixel'], *sizing, stdin_data: file, binmode: true)
      return output if status.success? && !output.empty?

      raise ConversionError, "img2sixel could not convert the image (#{status}): #{error.strip}"
    ensure
      file.pos = position if position
    end

    def encode_for_ansi(file, size = nil)
      width, height = ansi_bounds(size)
      AnsiEncoder.encode(png_source(file, width, height), width: width, height: height)
    end

    def ansi_bounds(size)
      width = AnsiEncoder.terminal_width
      return [width, nil] unless size

      [[width, size[0]].min, size[1] * 2]
    end

    def png_source(file, width, height)
      type = FastImage.type(file)
      return file if type == :png

      validate_raster(file, type)
      command, executable = image_magick_command
      raise UnsupportedFormat, unsupported_format_message(type) unless command

      PngConverter.convert(file, type: type, command: command, executable: executable, bounds: [width, height])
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
      candidates = path_entries.lazy.flat_map { |path| exts.lazy.map { |ext| File.join(path, "#{cmd}#{ext}") } }
      candidates.find { |exe| executable_file?(exe) && (!block_given? || yield(exe)) }
    end

    def path_entries
      path = ENV['PATH'] || (return [])
      return [Dir.pwd] if path.empty?

      path.split(File::PATH_SEPARATOR, -1).map { |entry| entry.empty? ? Dir.pwd : entry }
    end

    def executable_file?(path)
      File.executable?(path) && !File.directory?(path)
    end
  end
end
