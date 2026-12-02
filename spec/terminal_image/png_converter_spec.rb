# frozen_string_literal: true

require 'terminal_image'

RSpec.describe TerminalImage::PngConverter do
  it 'converts a GIF to PNG with the installed ImageMagick' do
    command, executable = TerminalImage.send(:image_magick_command)
    skip 'ImageMagick is not installed' unless command

    png = described_class.convert(File.open('spec/files/sample.gif'), command: command, executable: executable)

    expect(FastImage.type(png)).to eq(:png)
    expect(FastImage.size(png)).to eq([150, 150])
  end

  [
    ['orientation-6.jpg', [1, 3], 'rotates a JPEG with EXIF Orientation 6 clockwise'],
    ['orientation-none.jpg', [3, 1], 'preserves the layout of a JPEG without EXIF orientation']
  ].each do |filename, dimensions, description|
    it description do
      command, executable = TerminalImage.send(:image_magick_command)
      skip 'ImageMagick is not installed' unless command

      image = File.open("spec/files/#{filename}", 'rb') do |jpeg|
        png = described_class.convert(jpeg, command: command, executable: executable)
        ChunkyPNG::Image.from_io(png)
      end

      expect([image.width, image.height]).to eq(dimensions)
      expect(image.pixels).to eq([0, 128, 255].map { |gray| ChunkyPNG::Color.rgb(gray, gray, gray) })
    end
  end

  describe '.validated_image_magick?' do
    it 'rejects an executable that disappears before its identity is checked' do
      Dir.mktmpdir do |directory|
        path = File.join(directory, 'magick')

        expect(Open3).not_to receive(:capture2e)
        expect(described_class.validated_image_magick?('magick', path)).to be(false)
      end
    end
  end

  describe '.image_magick?' do
    it 'accepts a command that reports ImageMagick' do
      allow(Open3).to receive(:capture2e) { ["Version: ImageMagick 7.1.1\n", instance_double(Process::Status, success?: true)] }
      expect(described_class.image_magick?('convert')).to be(true)
    end

    it 'rejects another program with the same name' do
      allow(Open3).to receive(:capture2e) { ['Invalid drive specification', instance_double(Process::Status, success?: false)] }
      expect(described_class.image_magick?('convert')).to be(false)
    end

    it 'rejects a command that cannot be run' do
      allow(Open3).to receive(:capture2e).and_raise(Errno::ENOENT)
      expect(described_class.image_magick?('convert')).to be(false)
    end
  end
end
