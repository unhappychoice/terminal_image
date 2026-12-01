# frozen_string_literal: true

require 'terminal_image'

RSpec.describe TerminalImage::PngConverter do
  def write_converter(directory, script, name: 'magick')
    path = File.join(directory, name)
    File.write(path, "#!#{RbConfig.ruby}\n#{script}")
    File.chmod(0o755, path)
    path
  end

  it 'converts a GIF to PNG with the installed ImageMagick' do
    command, executable = TerminalImage.send(:image_magick_command)
    skip 'ImageMagick is not installed' unless command

    png = described_class.convert(File.open('spec/files/sample.gif'), command: command, executable: executable)

    expect(FastImage.type(png)).to eq(:png)
    expect(FastImage.size(png)).to eq([150, 150])
  end

  describe 'subprocess deadlines' do
    it 'reaps a stalled version probe and releases another validation waiting on the lock' do
      stub_const('TerminalImage::PngConverter::PROBE_TIMEOUT', 1)
      Dir.mktmpdir do |directory|
        pid_path = File.join(directory, 'probe.pid')
        stalled = write_converter(directory, <<~RUBY)
          File.write(#{pid_path.inspect}, Process.pid)
          sleep 5
        RUBY
        healthy = write_converter(directory, "warn 'Version: ImageMagick'\n", name: 'convert')

        first = Thread.new { described_class.validated_image_magick?('magick', stalled) }
        Timeout.timeout(3) { sleep 0.01 until File.size?(pid_path) }
        second = Thread.new { described_class.validated_image_magick?('convert', healthy) }

        expect(second.join(3)&.value).to be(true)
        expect(first.value).to be(false)
        expect { Process.kill(0, File.read(pid_path).to_i) }.to raise_error(Errno::ESRCH)
      ensure
        first&.join
        second&.join
      end
    end

    it 'raises ConversionTimeout and reaps a converter stalled after consuming its input' do
      stub_const('TerminalImage::PngConverter::CONVERSION_TIMEOUT', 1)
      Dir.mktmpdir do |directory|
        pid_path = File.join(directory, 'conversion.pid')
        executable = write_converter(directory, <<~RUBY)
          if ARGV == ['-version']
            puts 'Version: ImageMagick'
          else
            abort 'Missing input' unless STDIN.read == 'image contents'
            File.write(#{pid_path.inspect}, Process.pid)
            sleep 5
          end
        RUBY

        expect(described_class.image_magick?(executable)).to be(true)
        expect do
          Timeout.timeout(3) do
            described_class.convert(StringIO.new('image contents'), command: 'magick', executable: executable)
          end
        end.to raise_error(TerminalImage::ConversionTimeout, /magick conversion timed out/)
        expect { Process.kill(0, File.read(pid_path).to_i) }.to raise_error(Errno::ESRCH)
      end
    end
  end

  describe '.validated_image_magick?' do
    it 'rejects an executable that disappears before its identity is checked' do
      Dir.mktmpdir do |directory|
        path = File.join(directory, 'magick')

        expect(Open3).not_to receive(:popen2)
        expect(described_class.validated_image_magick?('magick', path)).to be(false)
      end
    end
  end

  describe '.image_magick?' do
    it 'accepts a command that reports ImageMagick' do
      allow(described_class).to receive(:pipe) { ["Version: ImageMagick 7.1.1\n", instance_double(Process::Status, success?: true)] }
      expect(described_class.image_magick?('convert')).to be(true)
    end

    it 'rejects another program with the same name' do
      allow(described_class).to receive(:pipe) { ['Invalid drive specification', instance_double(Process::Status, success?: false)] }
      expect(described_class.image_magick?('convert')).to be(false)
    end

    it 'rejects a command that cannot be run' do
      allow(described_class).to receive(:pipe).and_raise(Errno::ENOENT)
      expect(described_class.image_magick?('convert')).to be(false)
    end
  end
end
