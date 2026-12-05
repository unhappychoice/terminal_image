# frozen_string_literal: true

RSpec.describe 'bounded previews' do
  def png(width, height)
    StringIO.new(ChunkyPNG::Image.new(width, height, ChunkyPNG::Color::WHITE).to_blob)
  end

  def plain(output)
    output.gsub(/\e\[[0-9;]*m/, '')
  end

  before do
    allow(TerminalImage::AnsiEncoder).to receive(:terminal_width).and_return(80)
    allow(ENV).to receive(:fetch).and_call_original
    allow(ENV).to receive(:fetch).with('TERM_PROGRAM', nil).and_return('iTerm.app')
    allow(IO).to receive(:console).and_return(nil)
  end

  it 'limits a tall PNG to two pixel rows per cell' do
    expect(plain(TerminalImage.encode(png(20, 80), size: [20, 4]))).to eq((['▀▀'] * 4).join("\n"))
  end

  it 'limits a wide PNG to the requested columns' do
    expect { TerminalImage.show(png(80, 20), size: [8, 20], sixel: false) }
      .to output("#{TerminalImage::AnsiEncoder.encode(png(8, 2))}\n").to_stdout
  end

  it 'keeps small previews at their original size' do
    expect(TerminalImage.encode(png(2, 1), size: [10, 10], sixel: false))
      .to eq(TerminalImage.encode(png(2, 1), sixel: false))
  end

  it 'honors the ANSI terminal width when it is smaller than the requested width' do
    expect(plain(TerminalImage.encode(png(100, 1), size: [100, 1], sixel: false)).length).to eq(80)
  end

  [false, [1], [1, 0], [1, 2.0], ['4', 2]].each do |size|
    it "rejects size #{size.inspect} before downloading" do
      expect(TerminalImage::URLDownload).not_to receive(:write)
      expect { TerminalImage.encode_url('https://example.com/image.png', size: size) }
        .to raise_error(ArgumentError, /two positive integers/)
    end
  end

  it 'forwards size to encode when downloading' do
    allow(TerminalImage::URLDownload).to receive(:write) { |_, file| file.write(png(20, 80).string) }
    output = TerminalImage.encode_url('https://example.com/image.png', size: [10, 4], sixel: false)
    expect(plain(output)).to eq((['▀▀'] * 4).join("\n"))
  end

  context 'with native cell metrics' do
    before do
      stub_const('TerminalImage::PreviewSize::WINSIZE_REQUEST', 0x5413)
      console = instance_double(IO)
      allow(IO).to receive(:console).and_return(console)
      allow(console).to receive(:ioctl).with(0x5413, anything) do |_, buffer|
        buffer.replace([24, 80, 640, 384].pack('S4'))
      end
    end

    it 'requests fitted pixel dimensions from iTerm2 and streams the original bytes' do
      source = png(40, 120)
      expected = "\e]1337;File=inline=1;width=11px;height=32px:#{Base64.strict_encode64(source.string)}\a"
      expect(TerminalImage.encode(source, size: [10, 2])).to eq(expected)
      source.rewind
      expect { TerminalImage.show(source, size: [10, 2]) }.to output("#{expected}\n").to_stdout
    end

    it 'keeps the original iTerm2 dimensions when they fit' do
      expect(TerminalImage.encode(png(5, 8), size: [1, 1])).to include('width=5px;height=8px:')
    end

    it 'sends a resized PNG to Kitty when both terminal markers are set' do
      allow(ENV).to receive(:[]).and_call_original
      { 'TERM' => 'xterm-kitty', 'TMUX' => nil, 'STY' => nil }.each do |key, value|
        allow(ENV).to receive(:[]).with(key).and_return(value)
      end
      output = TerminalImage.encode(png(120, 40), size: [3, 10])
      payload = output.match(/;([^;]+)\e\\/)[1]
      image = ChunkyPNG::Image.from_blob(Base64.strict_decode64(payload))
      expect([image.width, image.height]).to eq([24, 8])
      expect { TerminalImage.show(png(120, 40), size: [3, 10]) }.to output("#{output}\n").to_stdout
    end

    it 'passes fitted dimensions to the Sixel converter' do
      expect(TerminalImage.encode(png(40, 120), sixel: true, size: [10, 2])).to include('"1;1;11;32')
    end

    context 'with a binary PPM' do
      let(:source) { StringIO.new("P6\n# Red image\n32 8\n255\n".b + ("\xff\0\0".b * 256)) }

      it 'encodes and shows a proportionally scaled preview' do
        source.pos = 4
        output = TerminalImage.encode(source, sixel: true, size: [1, 1])

        expect(output).to include('"1;1;8;2')
        expect(source.pos).to eq(4)
        expect { TerminalImage.show(source, sixel: true, size: [1, 1]) }.to output("#{output}\n").to_stdout
        expect(source.pos).to eq(4)
      end

      it 'encodes and shows the original dimensions when the image fits' do
        original = TerminalImage.encode(source, sixel: true)

        expect(original).to include('"1;1;32;8')
        expect(TerminalImage.encode(source, sixel: true, size: [5, 2])).to eq(original)
        expect { TerminalImage.show(source, sixel: true, size: [5, 2]) }.to output("#{original}\n").to_stdout
      end

      it 'rejects an invalid PPM header' do
        expect { TerminalImage.encode(StringIO.new("P6\n0 8\n255\n"), sixel: true, size: [1, 1]) }
          .to raise_error(TerminalImage::UnsupportedFormat, 'Could not determine image dimensions')
      end
    end

    it 'raises InvalidImage when an iTerm2 preview has unknown dimensions' do
      expect { TerminalImage.encode(StringIO.new('invalid image'), size: [1, 1]) }
        .to raise_error(TerminalImage::InvalidImage, 'Could not determine image dimensions')
    end

    it 'writes nothing when an iTerm2 preview has unknown dimensions' do
      expect do
        expect { TerminalImage.show(StringIO.new('invalid image'), size: [1, 1]) }
          .to raise_error(TerminalImage::InvalidImage, 'Could not determine image dimensions')
      end.to output('').to_stdout
    end
  end
end
