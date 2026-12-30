# frozen_string_literal: true

RSpec.describe 'Kitty PNG resizing' do
  let(:size) { [192, 144] }
  let(:image) do
    pixels = Random.new(42).bytes(256 * 192 * 4).unpack('N*')
    pixels[0] = 0x12345600
    pixels[2] = 0xabcdef80
    pixels[3] = 0x123456ff
    ChunkyPNG::Image.new(256, 192, pixels)
  end
  let(:interlace) { false }
  let(:blob) { image.to_blob(color_mode: ChunkyPNG::COLOR_TRUECOLOR_ALPHA, interlace:) }

  before do
    allow(ENV).to receive(:[]).and_call_original
    { 'TERM' => 'xterm-kitty', 'TMUX' => nil, 'STY' => nil }.each do |key, value|
      allow(ENV).to receive(:[]).with(key).and_return(value)
    end
    allow(TerminalImage::PreviewSize).to receive(:pixel_bounds).with(size).and_return(size)
  end

  shared_examples 'a spooled Kitty preview' do
    it 'preserves fitted RGBA pixels across multiple PNG chunks and Kitty frames' do
      output = TerminalImage.encode(StringIO.new(blob), size:)
      stub_const('TerminalImage::RetainedOutput::MAX_BYTES', 1)
      track_spool
      expect { TerminalImage.show(StringIO.new(blob), size:) }.to output("#{output}\n").to_stdout
      expect_spool_released

      payloads = output.scan(/\e_G[^;]+;([^\e]*)\e\\/).flatten
      png = Base64.strict_decode64(payloads.join)
      chunks = ChunkyPNG::Datastream.from_blob(png).data_chunks
      expect(chunks.size).to be > 1
      expect(chunks.map { |chunk| chunk.content.bytesize }).to all(be <= 16_384)
      expect(ChunkyPNG::Image.from_blob(png)).to eq(image.resample_nearest_neighbor(*size))
    end

    %i[encode encode_url].each do |method|
      it "stops compression before the last fitted row and removes the temporary file for #{method}" do
        stub_const('TerminalImage::RetainedOutput::MAX_BYTES', 24_000)
        allow(TerminalImage::URLDownload).to receive(:write) { |_, file| file.write(blob) }
        input = method == :encode ? StringIO.new(blob) : 'https://example.com/image.png'
        rows = 0
        allow(TerminalImage::PngPreviewDecoder).to receive(:each_row).and_wrap_original do |each_row, *args, &emit|
          each_row.call(*args) do |row|
            rows += 1
            emit.call(row)
          end
        end
        track_spool

        expect { TerminalImage.public_send(method, input, size:) }
          .to raise_error(TerminalImage::ImageTooLarge, 'Inline image output exceeds the 24000 byte limit')
        expect(rows).to be_between(1, size.last - 1)
        expect_spool_released
      end
    end
  end

  include_examples 'a spooled Kitty preview'

  context 'with an Adam7 PNG' do
    let(:interlace) { true }

    include_examples 'a spooled Kitty preview'
  end

  it 'checks the fitted PNG when the original file exceeds the output limit' do
    expected = TerminalImage.encode(StringIO.new(blob), size:)
    expect(blob.bytesize).to be > expected.bytesize
    stub_const('TerminalImage::RetainedOutput::MAX_BYTES', expected.bytesize)

    Tempfile.create(binmode: true) do |file|
      file.write(blob)
      expect(TerminalImage.encode(file, size:)).to eq(expected)
    end
  end

  it 'writes compressed data before the final row without collecting a canvas' do
    source = StringIO.new(blob)
    track_spool
    expect(TerminalImage::PngPreviewDecoder).not_to receive(:decode)
    expect(TerminalImage::PngPreviewDecoder).to receive(:each_row).and_wrap_original do |decode, *args, &emit|
      index = 0
      decode.call(*args) do |row|
        expect(@spool.pos).to be > 16_384 if index == size.last - 1
        emit.call(row)
        index += 1
      end
    end

    TerminalImage.encode(source, size:)
    expect_spool_released
    expect(source).not_to be_closed
  end

  it 'discards the spool without displaying frames when the last IDAT checksum fails' do
    data = blob.dup
    data.setbyte(-13, data.getbyte(-13) ^ 1)
    expect { TerminalImage.encode(StringIO.new(data), size:) }.to raise_error(ChunkyPNG::CRCMismatch)

    track_spool
    expect do
      expect { TerminalImage.show(StringIO.new(data), size:) }.to raise_error(ChunkyPNG::CRCMismatch)
    end.not_to output.to_stdout
    expect_spool_released
  end

  it 'rejects oversized previews during preparation through a delegating backend' do
    backend = Module.new do
      def self.prepare(...)
        TerminalImage::KittyEncoder.prepare(...)
      end
    end
    allow(TerminalImage).to receive(:select_native_backend).and_return(backend)
    stub_const('TerminalImage::RetainedOutput::MAX_BYTES', 24_000)
    expect(backend).not_to receive(:encode)

    expect { TerminalImage.encode(StringIO.new(blob), size:) }.to raise_error(TerminalImage::ImageTooLarge)
  end

  it 'releases the spool when encoding exceeds the output limit' do
    track_spool
    stub_const('TerminalImage::RetainedOutput::MAX_BYTES', 1)

    expect { TerminalImage.encode(StringIO.new(blob), size:) }.to raise_error(TerminalImage::ImageTooLarge)
    expect_spool_released
  end

  it 'releases the spool when writing a Kitty frame fails' do
    track_spool
    expect($stdout).to receive(:write).with(/\A\e_G/).and_raise(Errno::EPIPE)

    expect { TerminalImage.show(StringIO.new(blob), size:) }.to raise_error(Errno::EPIPE)
    expect_spool_released
  end

  it 'keeps caller-owned tempfiles open with and without resizing' do
    source = Tempfile.new(binmode: true)
    [blob, ChunkyPNG::Image.new(1, 1).to_blob].each do |data|
      source.rewind
      source.truncate(0)
      source.write(data)
      TerminalImage.encode(source, size:)
      expect(source).not_to be_closed
    end
  ensure
    source&.close!
  end

  def track_spool
    allow(Tempfile).to receive(:create).and_call_original
    expect(Tempfile).to receive(:create).with(binmode: true).and_wrap_original do |create, **options, &render|
      create.call(**options) do |file|
        @spool = file
        render.call(file)
      end
    end
  end

  def expect_spool_released
    expect(@spool).to be_closed
    expect(File).not_to exist(@spool.path)
  end
end
