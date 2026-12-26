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
    allow(ENV).to receive(:[]).and_call_original
    %w[TERM TMUX STY].each { |key| allow(ENV).to receive(:[]).with(key).and_return(nil) }
    allow(ENV).to receive(:fetch).and_call_original
    allow(ENV).to receive(:fetch).with('TERM_PROGRAM', nil).and_return('iTerm.app')
    allow(IO).to receive(:console).and_return(nil)
  end

  it 'limits a tall PNG to two pixel rows per cell' do
    expect(plain(TerminalImage.encode(png(20, 80), size: [20, 4]))).to eq((['▀▀'] * 4).join("\n"))
  end

  {
    'Kitty' => ['xterm-kitty', nil, "\e_G"],
    'iTerm2' => [nil, nil, "\e]1337;"],
    'explicit Sixel' => [nil, true, "\eP"]
  }.each do |backend, (term, sixel, prefix)|
    context "with #{backend} selected" do
      before { allow(ENV).to receive(:[]).with('TERM').and_return(term) }

      it 'skips geometry lookup for unsized previews' do
        expect(TerminalImage::PreviewSize).not_to receive(:pixel_bounds)

        encoded = TerminalImage.encode(png(20, 80), sixel: sixel)
        expect(encoded).to start_with(prefix)
        expect { TerminalImage.show(png(20, 80), sixel: sixel) }.to output("#{encoded}\n").to_stdout
      end

      it 'preserves the cell limits for ANSI when pixel bounds are unavailable' do
        output = TerminalImage.encode(png(20, 80), sixel: sixel, size: [20, 4])
        expect(plain(output)).to eq((['▀▀'] * 4).join("\n"))
        expect { TerminalImage.show(png(20, 80), sixel: sixel, size: [20, 4]) }.to output("#{output}\n").to_stdout
      end
    end
  end

  it 'limits a wide PNG to the requested columns' do
    source = png(80, 20)
    source.pos = 4

    expect { TerminalImage.show(source, size: [8, 20], sixel: false) }
      .to output("#{TerminalImage::AnsiEncoder.encode(png(8, 2))}\n").to_stdout
  end

  it 'fits a PNG with pixel density metadata using its raster dimensions' do
    image = ChunkyPNG::Image.new(80, 20, ChunkyPNG::Color::WHITE)
    stream = image.to_datastream
    stream.physical_chunk = ChunkyPNG::Chunk::Physical.new(3780, 7560, :meters)

    output = TerminalImage.encode(StringIO.new(stream.to_blob), size: [8, 2], sixel: false)

    expect(output).to eq("\e[38;2;255;255;255m\e[48;2;255;255;255m#{'▀' * 8}\e[0m")
  end

  it 'keeps small previews at their original size' do
    expect(TerminalImage.encode(png(2, 1), size: [10, 10], sixel: false))
      .to eq(TerminalImage.encode(png(2, 1), sixel: false))
  end

  it 'honors the ANSI terminal width when it is smaller than the requested width' do
    expect(plain(TerminalImage.encode(png(100, 1), size: [100, 1], sixel: false)).length).to eq(80)
  end

  %i[encode show].each do |method|
    [false, [1], [1, 2, 3], [0, 2], [1, -1], [1, 2.0], ['4', 2]].each do |size|
      it "#{method} rejects size #{size.inspect} before reading the image or printing a preview" do
        source = png(2, 2)
        expect(source).not_to receive(:read)

        expect { TerminalImage.public_send(method, source, size: size) }
          .to raise_error(ArgumentError, 'size must be [columns, rows] with two positive integers')
          .and output('').to_stdout
      end
    end
  end

  %i[encode_url show_url].each do |method|
    [false, [1], [1, 0], [1, 2.0], ['4', 2]].each do |size|
      it "#{method} rejects size #{size.inspect} before downloading" do
        expect(TerminalImage::URLDownload).not_to receive(:write)
        expect { TerminalImage.public_send(method, 'https://example.com/image.png', size: size) }
          .to raise_error(ArgumentError, /two positive integers/)
      end
    end
  end

  it 'forwards size to encode when downloading' do
    allow(TerminalImage::URLDownload).to receive(:write) { |_, file| file.write(png(20, 80).string) }
    output = TerminalImage.encode_url('https://example.com/image.png', size: [10, 4], sixel: false)
    expect(plain(output)).to eq((['▀▀'] * 4).join("\n"))
  end

  { [10, 4] => [2, 8], [1, 4] => [1, 4] }.each do |size, dimensions|
    it "prints a downloaded PNG fitted to #{size.inspect} with show_url" do
      allow(TerminalImage::URLDownload).to receive(:write) { |_, file| file.write(png(20, 80).string) }
      expected = TerminalImage.encode(png(*dimensions), sixel: false)

      expect { TerminalImage.show_url('https://example.com/image.png', size: size, sixel: false) }
        .to output("#{expected}\n").to_stdout
    end
  end

  it 'renders a bounded ANSI preview when the console rejects the window size request' do
    stub_const('TerminalImage::PreviewSize::WINSIZE_REQUEST', 0x5413)
    console = instance_double(IO)
    allow(IO).to receive(:console).and_return(console)
    allow(console).to receive(:ioctl).with(0x5413, anything).and_raise(Errno::ENOTTY)
    allow(ENV).to receive(:[]).and_call_original
    allow(ENV).to receive(:[]).with('TERM').and_return('xterm')

    output = TerminalImage.encode(png(20, 80), size: [20, 4])

    expect(output).to start_with("\e[38;2;")
    expect(plain(output)).to eq((['▀▀'] * 4).join("\n"))
  end

  {
    'pixel dimensions' => [24, 80, 0, 0],
    'rows' => [0, 80, 640, 384],
    'columns' => [24, 0, 640, 384]
  }.each do |missing, dimensions|
    it "renders a bounded ANSI preview when the console reports zero #{missing}" do
      stub_const('TerminalImage::PreviewSize::WINSIZE_REQUEST', 0x5413)
      console = instance_double(IO)
      allow(IO).to receive(:console).and_return(console)
      allow(console).to receive(:ioctl).with(0x5413, anything) do |_, buffer|
        buffer.replace(dimensions.pack('S4'))
      end
      allow(ENV).to receive(:[]).and_call_original
      allow(ENV).to receive(:[]).with('TERM').and_return('xterm')

      expected = (["\e[38;2;255;255;255m\e[48;2;255;255;255m▀▀\e[0m"] * 4).join("\n")

      expect(TerminalImage.encode(png(20, 80), size: [20, 4])).to eq(expected)
      expect { TerminalImage.show(png(20, 80), size: [20, 4]) }.to output("#{expected}\n").to_stdout
    end
  end

  context 'with fractional native cell dimensions' do
    before do
      stub_const('TerminalImage::PreviewSize::WINSIZE_REQUEST', 0x5413)
      console = instance_double(IO)
      allow(IO).to receive(:console).and_return(console)
      allow(console).to receive(:ioctl).with(0x5413, anything) do |_, buffer|
        buffer.replace([24, 80, 639, 383].pack('S4'))
      end
    end

    it 'preserves the reported pixel dimensions for the full grid' do
      expect(TerminalImage::PreviewSize.pixel_bounds([80, 24])).to eq([639, 383])
    end

    it 'rounds down proportional pixel bounds for part of the grid' do
      expect(TerminalImage::PreviewSize.pixel_bounds([40, 12])).to eq([319, 191])
    end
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

    {
      'without a size limit' => [40, 120, nil, 40, 120],
      'when the image fits' => [5, 8, [1, 1], 5, 8],
      'when the image must shrink' => [40, 120, [10, 2], 11, 32]
    }.each do |scenario, (width, height, size, display_width, display_height)|
      context scenario do
        let(:source) { png(width, height) }
        let(:expected) do
          payload = Base64.strict_encode64(source.string)
          "\e]1337;File=inline=1;width=#{display_width}px;height=#{display_height}px:#{payload}\a"
        end

        it 'encodes the original bytes with one dimension probe' do
          source.pos = 4
          expect(FastImage).to receive(:size).with(source).once.and_call_original

          expect(TerminalImage.encode(source, size: size)).to eq(expected)
        end

        it 'streams the original bytes with one dimension probe' do
          expect(FastImage).to receive(:size).with(source).once.and_call_original

          expect { TerminalImage.show(source, size: size) }.to output("#{expected}\n").to_stdout
        end
      end
    end

    context 'with Kitty selected' do
      before do
        allow(ENV).to receive(:[]).and_call_original
        { 'TERM' => 'xterm-kitty', 'TMUX' => nil, 'STY' => nil }.each do |key, value|
          allow(ENV).to receive(:[]).with(key).and_return(value)
        end
      end

      { 'needs resizing' => [10, 10], 'already fits' => [20, 10] }.each do |description, size|
        it "encodes and shows a partially read PNG that #{description}" do
          File.open('spec/files/sample.png', 'rb') do |source|
            expected = TerminalImage.encode(source, size: size)
            # FastImage 2.0.0 reads dimensions from the current position.
            expect(FastImage).to receive(:size).with(have_attributes(pos: 0)).twice.and_call_original

            source.pos = 16
            expect(TerminalImage.encode(source, size: size)).to eq(expected)
            source.pos = 16
            expect { TerminalImage.show(source, size: size) }.to output("#{expected}\n").to_stdout
          end
        end
      end

      it 'sends a resized PNG to Kitty when both terminal markers are set' do
        output = TerminalImage.encode(png(120, 40), size: [3, 10])
        payload = output.match(/;([^;]+)\e\\/)[1]
        image = ChunkyPNG::Image.from_blob(Base64.strict_decode64(payload))
        expect([image.width, image.height]).to eq([24, 8])
        expect { TerminalImage.show(png(120, 40), size: [3, 10]) }.to output("#{output}\n").to_stdout
      end

      context 'with an incompressible resized PNG' do
        let(:size) { [16, 8] }
        let(:source) do
          pixels = Random.new(42).bytes(256 * 256 * 4).unpack('N*')
          StringIO.new(ChunkyPNG::Image.new(256, 256, pixels).to_blob)
        end

        %i[encode encode_url].each do |method|
          it "stops decoding before the last fitted row and removes the temporary file for #{method}" do
            stub_const('TerminalImage::Base64Payload::MAX_OUTPUT_BYTES', 24_000)
            allow(TerminalImage::URLDownload).to receive(:write) { |_, file| file.write(source.string) }
            input = method == :encode ? source : 'https://example.com/image.png'
            rows = 0
            allow(TerminalImage::PngPreviewDecoder).to receive(:each_row).and_wrap_original do |each_row, *args, &emit|
              each_row.call(*args) do |row|
                rows += 1
                emit.call(row)
              end
            end
            preview = Tempfile.new(binmode: true)
            path = preview.path
            expect(Tempfile).to receive(:new).with(binmode: true).and_return(preview)

            expect { TerminalImage.public_send(method, input, size: size) }
              .to raise_error(TerminalImage::ImageTooLarge, 'Inline image output exceeds the 24000 byte limit')
            expect(rows).to be_between(1, 127)
            expect(preview).to be_closed
            expect(File.exist?(path)).to be(false)
          end
        end

        it 'preserves exact-fit frames, checks framing overhead and streams larger previews' do
          expected = TerminalImage.encode(source, size: size)
          stub_const('TerminalImage::Base64Payload::MAX_OUTPUT_BYTES', expected.bytesize)
          expect(TerminalImage.encode(source, size: size)).to eq(expected)

          stub_const('TerminalImage::Base64Payload::MAX_OUTPUT_BYTES', expected.bytesize - 1)
          expect { TerminalImage.encode(source, size: size) }.to raise_error(TerminalImage::ImageTooLarge)

          stub_const('TerminalImage::Base64Payload::MAX_OUTPUT_BYTES', 24_000)
          expect { TerminalImage.show(source, size: size) }.to output("#{expected}\n").to_stdout
        end
      end

      it 'sends the original PNG when it fits the requested size' do
        source = png(24, 8)
        expected = TerminalImage::KittyEncoder.encode(source)
        expect(TerminalImage.const_get(:BoundedPngDatastream)).not_to receive(:from_io)

        expect(TerminalImage.encode(source, size: [3, 10])).to eq(expected)
      end

      it 'sends the original Kitty payload when it already fits' do
        original = TerminalImage.encode(png(8, 4))

        expect(TerminalImage.encode(png(8, 4), size: [1, 1])).to eq(original)
        expect { TerminalImage.show(png(8, 4), size: [1, 1]) }.to output("#{original}\n").to_stdout
      end

      it 'rejects a PNG without usable dimensions before writing Kitty output' do
        source = png(8, 4)
        allow(FastImage).to receive(:size).with(source).and_return(nil)

        expect do
          expect { TerminalImage.show(source, size: [1, 1]) }
            .to raise_error(TerminalImage::UnsupportedFormat, 'Could not determine image dimensions')
        end.not_to output.to_stdout
      end

      it 'rejects truncated Adam7 scanlines before writing a resized Kitty preview' do
        stream = ChunkyPNG::Image.new(120, 40).to_datastream(interlace: true)
        data = stream.imagedata.byteslice(0...-1)
        stream.data_chunks = ChunkyPNG::Chunk::ImageData.split_in_chunks(data)
        source = StringIO.new(stream.to_blob)

        expect { TerminalImage.encode(source, size: [3, 10]) }
          .to raise_error(ChunkyPNG::ExpectationFailed, 'Invalid stream length!')
        expect do
          expect { TerminalImage.show(source, size: [3, 10]) }
            .to raise_error(ChunkyPNG::ExpectationFailed, 'Invalid stream length!')
        end.not_to output.to_stdout
      end

      it 'rejects oversized parsed dimensions before fitting a preview' do
        stream = ChunkyPNG::Image.new(1, 1).to_datastream
        stream.header_chunk.width = stream.header_chunk.height = 8000
        expect(TerminalImage::PreviewSize).not_to receive(:fit)
        expect(TerminalImage::PngDownsampler).not_to receive(:new)

        expect { TerminalImage.encode(StringIO.new(stream.to_blob), size: [3, 10]) }
          .to raise_error(TerminalImage::ImageTooLarge,
                          '8000x8000 exceeds the 50000000 pixel limit for local raster processing')
      end

      it 'rejects duplicate headers before fitting a preview' do
        stream = ChunkyPNG::Image.new(120, 40).to_datastream
        stream.other_chunks << stream.header_chunk.dup
        expect(TerminalImage::PreviewSize).not_to receive(:fit)
        expect(TerminalImage::PngDownsampler).not_to receive(:new)

        expect { TerminalImage.encode(StringIO.new(stream.to_blob), size: [3, 10]) }
          .to raise_error(ChunkyPNG::ExpectationFailed, 'Duplicate IHDR chunk')
      end
    end

    it 'passes fitted dimensions to the Sixel converter' do
      expect(TerminalImage.encode(png(40, 120), sixel: true, size: [10, 2])).to include('"1;1;11;32')
    end

    ["\n", "\r\n", "\t", ' '].each do |whitespace|
      it "preserves the aspect ratio when a Sixel repeat contains #{whitespace.inspect}" do
        source = StringIO.new("\eP0;0;0q#0;2;100;0;0!8~!12#{whitespace}~\e\\")

        expect(TerminalImage.encode(source, sixel: true)).to include('"1;1;20;6#')
        expect(TerminalImage.encode(source, sixel: true, size: [1, 1])).to include('"1;1;8;2#')
      end
    end

    { 'newline' => "\n", 'semicolon' => ';' }.each do |name, separator|
      it "fits a Sixel whose repeat count is interrupted by a #{name}" do
        source = StringIO.new("\eP0;0;0q#0;2;100;0;0!8~$!8#{separator}2?~\e\\")

        expect(TerminalImage.encode(source, sixel: true)).to include('"1;1;9;6#')
        expect(TerminalImage.encode(source, sixel: true, size: [1, 1])).to include('"1;1;8;5#')
      end
    end

    context 'with one pixel per cell' do
      before do
        allow(TerminalImage::PreviewSize).to receive(:window_size).and_return([24, 80, 80, 24])
      end

      {
        'PNG' => { [20, 20] => '12;6', [6, 6] => '6;3' },
        'GIF' => { [20, 20] => '10;10', [6, 6] => '6;6' }
      }.each do |format, cases|
        cases.each do |size, dimensions|
          it "reuses the #{format} header for encode and show with size #{size.inspect}" do
            source = format == 'PNG' ? png(12, 6) : StringIO.new(File.binread('spec/files/looping.gif'))
            source.pos = 3
            expect(FastImage).not_to receive(:size)
            expect(FastImage).not_to receive(:type)
            expect(TerminalImage::SixelInputSize).not_to receive(:sixel_header)

            output = TerminalImage.encode(source, sixel: true, size: size)
            expect(output).to match(/"1;1;#{dimensions}(?!\d)/)
            expect(source.pos).to eq(3)
            expect { TerminalImage.show(source, sixel: true, size: size) }.to output("#{output}\n").to_stdout
            expect(source.pos).to eq(3)
          end
        end
      end

      context 'with Softimage PIC input' do
        header = [0x5380f634, 3.0, 'PICT', 8, 8, 1.0, 3, 0].pack('Ngx80a4nngnn')

        it 'encodes and shows an 8x8 raster within 4x4 bounds' do
          source = StringIO.new(header + [0, 8, 0, 224].pack('C*') + ("\xff\0\0".b * 64))
          source.pos = 3
          output = TerminalImage.encode(source, sixel: true, size: [4, 4])

          expect(output).to include('"1;1;4;4#')
          expect(source.pos).to eq(3)
          expect { TerminalImage.show(source, sixel: true, size: [4, 4]) }.to output("#{output}\n").to_stdout
          expect(source.pos).to eq(3)
        end

        {
          'a truncated marker' => header.byteslice(0, 91),
          'a truncated height' => header.byteslice(0, 95),
          'a truncated header' => header.byteslice(0, 103),
          'an invalid signature' => header.sub('S', 'X'),
          'an invalid marker' => header.sub('PICT', 'XXXX'),
          'a zero width' => header.dup.tap { |data| data.setbyte(93, 0) },
          'a zero height' => header.dup.tap { |data| data.setbyte(95, 0) }
        }.each do |description, malformed|
          it "rejects #{description} before conversion" do
            source = StringIO.new(malformed)
            source.pos = 3
            expect(Process).not_to receive(:spawn)

            expect { TerminalImage.encode(source, sixel: true, size: [4, 4]) }
              .to raise_error(TerminalImage::UnsupportedFormat, 'Could not determine image dimensions')
            expect(source.pos).to eq(3)
          end
        end
      end

      context 'with Radiance HDR input' do
        let(:header) { "#?RADIANCE\nGAMMA=0.454545\nFORMAT=32-bit_rle_rgbe\n\n" }
        let(:scanline) { [2, 2, 0, 8, 136, 128, 136, 0, 136, 0, 136, 129].pack('C*') }

        { 4 => 4, 12 => 8 }.each do |bound, pixels|
          it "encodes and shows an 8x8 image within #{bound}x#{bound} pixels" do
            source = StringIO.new("#{header}-Y 8 +X 8\n".b + (scanline * 8))
            source.pos = 3
            size = [bound, bound]
            output = TerminalImage.encode(source, sixel: true, size: size)

            expect(output).to match(/"1;1;#{pixels};#{pixels}(?!\d)/)
            expect(source.pos).to eq(3)
            expect { TerminalImage.show(source, sixel: true, size: size) }.to output("#{output}\n").to_stdout
            expect(source.pos).to eq(3)
          end
        end

        [nil, [4, 4]].each do |size|
          it "checks the source pixel limit before conversion with size #{size.inspect}" do
            source = StringIO.new("#{header}-Y 8000 +X 7000\n")

            expect(Process).not_to receive(:spawn)
            expect { TerminalImage.encode(source, sixel: true, size: size) }
              .to raise_error(TerminalImage::ImageTooLarge, /7000x8000 exceeds/)
          end
        end

        it 'rejects a malformed resolution before conversion' do
          source = StringIO.new("#{header}-Y 8 +X 8junk\n")

          expect(Process).not_to receive(:spawn)
          expect { TerminalImage.show(source, sixel: true, size: [4, 4]) }
            .to raise_error(TerminalImage::UnsupportedFormat, 'Could not determine image dimensions')
        end
      end

      { [4, 2] => '3;1', [2, 1] => '2;1' }.each do |size, dimensions|
        context "with a JPEG and size #{size.inspect}" do
          let(:source) { StringIO.new(File.binread('spec/files/orientation-6.jpg')) }
          let(:expected) { /"1;1;#{dimensions}(?!\d)/ }

          before { expect_any_instance_of(FastImage).to receive(:size).once.and_call_original }

          it 'encodes the preview with one dimension probe' do
            expect(TerminalImage.encode(source, sixel: true, size: size)).to match(expected)
          end

          it 'streams the preview with one dimension probe' do
            expect { TerminalImage.show(source, sixel: true, size: size) }.to output(expected).to_stdout
          end
        end
      end

      it 'fits a JPEG without EXIF orientation' do
        File.open('spec/files/orientation-none.jpg', 'rb') do |source|
          output = TerminalImage.encode(source, sixel: true, size: [2, 1])

          expect(output).to match(/"1;1;2;1(?!\d)/)
        end
      end

      it 'fits an EXIF-rotated JPEG using its stored raster dimensions' do
        File.open('spec/files/orientation-6.jpg', 'rb') do |source|
          source.pos = 4
          output = TerminalImage.encode(source, sixel: true, size: [2, 1])

          expect(TerminalImage.encode(source, sixel: true, size: [1, 3])).to match(/"1;1;1;1(?!\d)/)
          expect(output).to match(/"1;1;2;1(?!\d)/)
          expect(TerminalImage.encode(source, sixel: true, size: [3, 1])).to match(/"1;1;3;1(?!\d)/)
          expect(source.pos).to eq(4)
          expect { TerminalImage.show(source, sixel: true, size: [2, 1]) }.to output("#{output}\n").to_stdout
          expect(source.pos).to eq(4)
        end
      end
    end

    {
      'P1' => "0 " * 256,
      'P2' => "255\n" + ("128 " * 256),
      'P3' => "255\n" + ("255 0 0 " * 256),
      'P4' => "\x00".b * 32,
      'P5' => "255\n".b + ("\x80".b * 256),
      'P6' => "255\n".b + ("\xff\0\0".b * 256)
    }.each do |format, raster|
      context "with a #{format} image" do
        let(:source) { StringIO.new("#{format}\n# Image header\n32 8\n".b + raster) }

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
      end
    end

    ["P1\n0 8\n", "P2\n32 8\n", "P3\n32 8\n65536\n", "P4\n32x 8\n",
     "P5\n32 8\n0\n", "P6\n0 8\n255\n"].each do |header|
      %i[encode show].each do |method|
        it "rejects #{header.inspect} before conversion in #{method}" do
          source = StringIO.new(header)

          expect(Process).not_to receive(:spawn)
          expect { TerminalImage.public_send(method, source, sixel: true, size: [1, 1]) }
            .to raise_error(TerminalImage::UnsupportedFormat, 'Could not determine image dimensions')
        end
      end
    end

    {
      '24-bit BMP' => -> {
        pixels = (("\x00\x00\xff".b * 17) + "\0") * 11
        'BM'.b + [54 + pixels.bytesize, 0, 54, 40, 17, 11, 1, 24].pack('V6v2x24') + pixels
      },
      'true-color TGA' => -> {
        [0, 0, 2, 0, 0, 0, 0, 0, 17, 11, 24, 0].pack('CCCvvCvvvvCC') + ("\x00\x00\xff".b * 187)
      },
      'indexed, run-length encoded TGA' => -> {
        [0, 1, 9, 0, 1, 24, 0, 0, 17, 11, 8, 0].pack('CCCvvCvvvvCC') + "\x00\x00\xff\xff\x00\xba\x00".b
      },
      'Sixel with raster attributes' => -> { "\eP0;0;0q\"1;1;17;11#0;2;100;0;0!10~\e\\".b },
      'Sixel with a newline before q' => -> { "\eP0;0;0\nq#0;2;100;0;0!17~-!17^\e\\".b },
      'Sixel with a tab before q' => -> { "\eP0;0;0\tq#0;2;100;0;0!17~-!17^\e\\".b },
      'Sixel with a space before q' => -> { "\eP0;0;0 q#0;2;100;0;0!17~-!17^\e\\".b },
      'Sixel with a vertical tab before q' => -> { "\eP0;0;0\vq#0;2;100;0;0!17~-!17^\e\\".b },
      'Sixel with a form feed before q' => -> { "\eP0;0;0\fq#0;2;100;0;0!17~-!17^\e\\".b },
      'Sixel with 0x9c inside the raster' => -> { "\eP0;0;0q#0;2;100;0;0!8~\x9c!9~-!17^\e\\".b },
      'Sixel with a second DCS inside the raster' => -> { "\ePq#0;2;100;0;0!8~\eP0;0;0q!9~-!17^\e\\".b },
      '8-bit Sixel without raster attributes' => -> { "\x900;0;0q#0;2;100;0;0!17~$?!16~-!17^\x9c".b }
    }.each do |format, fixture|
      context "with #{format} input" do
        let(:source) { StringIO.new(fixture.call) }

        it 'encodes and shows an 8x5 preview within one cell' do
          source.pos = 4
          output = TerminalImage.encode(source, sixel: true, size: [1, 1])

          expect(output).to include('"1;1;8;5#')
          expect(source.pos).to eq(4)
          expect { TerminalImage.show(source, sixel: true, size: [1, 1]) }.to output("#{output}\n").to_stdout
          expect(source.pos).to eq(4)
        end

        it 'encodes and shows the original dimensions when the image fits' do
          original = TerminalImage.encode(source, sixel: true)

          expect(original).to include('"1;1;17;11#')
          expect(TerminalImage.encode(source, sixel: true, size: [3, 1])).to eq(original)
          expect { TerminalImage.show(source, sixel: true, size: [3, 1]) }.to output("#{original}\n").to_stdout
        end
      end
    end

    it 'scans the Sixel raster once when fitting a preview' do
      source = StringIO.new("\ePq!17~-!17^\e\\")
      expect(TerminalImage::SixelInputSize).to receive(:raster_dimensions).once.and_call_original

      expect(TerminalImage.encode(source, sixel: true, size: [1, 1])).to include('"1;1;8;5#')
    end

    context 'with raster attributes after the painted Sixel data' do
      let(:raster) { "\eP0;0;0q#0;2;100;0;0!8~\"1;1;20;9" }

      it 'keeps the painted dimensions when the attributes end at the escape terminator' do
        source = StringIO.new(raster + "\e\\")
        original = TerminalImage.encode(source, sixel: true)

        expect(original).to include('"1;1;8;6#')
        expect(TerminalImage.encode(source, sixel: true, size: [1, 1])).to eq(original)
        expect { TerminalImage.show(source, sixel: true, size: [1, 1]) }.to output("#{original}\n").to_stdout
      end

      it 'uses the declared dimensions when another command follows the attributes' do
        source = StringIO.new(raster + "$\e\\")

        expect(TerminalImage.encode(source, sixel: true, size: [1, 1])).to include('"1;1;8;4#')
      end
    end

    { [20, 10] => [150, 150], [10, 5] => [80, 80] }.each do |size, (width, height)|
      it "encodes and shows a #{width}x#{height} Sixel preview while preserving the file position" do
        File.open('spec/files/sample.png', 'rb') do |source|
          source.pos = 16

          encoded = TerminalImage.encode(source, sixel: true, size: size)
          expect(encoded).to include(%("1;1;#{width};#{height}))
          expect(source.pos).to eq(16)

          expect { TerminalImage.show(source, sixel: true, size: size) }.to output("#{encoded}\n").to_stdout
          expect(source.pos).to eq(16)
        end
      end
    end

    %i[encode show].each do |method|
      it "preserves the Sixel input position when #{method} cannot determine the dimensions" do
        source = StringIO.new('invalid image')
        source.pos = 5

        expect { TerminalImage.public_send(method, source, sixel: true, size: [1, 1]) }
          .to raise_error(TerminalImage::UnsupportedFormat, 'Could not determine image dimensions')
        expect(source.pos).to eq(5)
      end
    end

    [nil, [1, nil], [0, 8], [5, -1]].each do |dimensions|
      [nil, [1, 1]].each do |size|
        context "with dimensions #{dimensions.inspect} and size #{size.inspect}" do
          let(:source) { png(5, 8) }

          before { expect(FastImage).to receive(:size).with(source).once.and_return(dimensions) }

          it 'rejects invalid iTerm2 dimensions during encoding' do
            expect { TerminalImage.encode(source, size: size) }
              .to raise_error(TerminalImage::InvalidImage, 'Could not determine image dimensions')
          end

          it 'rejects invalid iTerm2 dimensions before writing to stdout' do
            expect do
              expect { TerminalImage.show(source, size: size) }
                .to raise_error(TerminalImage::InvalidImage, 'Could not determine image dimensions')
            end.to output('').to_stdout
          end
        end
      end
    end
  end
end
