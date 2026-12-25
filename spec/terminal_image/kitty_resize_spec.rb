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
  let(:blob) { image.to_blob(color_mode: ChunkyPNG::COLOR_TRUECOLOR_ALPHA) }

  before do
    allow(ENV).to receive(:[]).and_call_original
    { 'TERM' => 'xterm-kitty', 'TMUX' => nil, 'STY' => nil }.each do |key, value|
      allow(ENV).to receive(:[]).with(key).and_return(value)
    end
    allow(TerminalImage::PreviewSize).to receive(:pixel_bounds).with(size).and_return(size)
  end

  it 'preserves fitted RGBA pixels across multiple PNG chunks and Kitty frames' do
    output = TerminalImage.encode(StringIO.new(blob), size:)
    expect { TerminalImage.show(StringIO.new(blob), size:) }.to output("#{output}\n").to_stdout

    payloads = output.scan(/\e_G[^;]+;([^\e]*)\e\\/).flatten
    png = Base64.strict_decode64(payloads.join)
    chunks = ChunkyPNG::Datastream.from_blob(png).data_chunks
    expect(chunks.size).to be > 1
    expect(chunks.map { |chunk| chunk.content.bytesize }).to all(be <= 16_384)
    expect(ChunkyPNG::Image.from_blob(png)).to eq(image.resample_nearest_neighbor(*size))
  end

  it 'writes compressed data before the final row without collecting a canvas' do
    source = StringIO.new(blob)
    spool = Tempfile.new(binmode: true)
    expect(Tempfile).to receive(:new).and_return(spool)
    expect(TerminalImage::PngPreviewDecoder).not_to receive(:decode)
    expect(TerminalImage::PngPreviewDecoder).to receive(:each_row).and_wrap_original do |decode, *args, &emit|
      index = 0
      decode.call(*args) do |row|
        expect(spool.pos).to be > 16_384 if index == size.last - 1
        emit.call(row)
        index += 1
      end
    end

    TerminalImage.encode(source, size:)
    expect(spool).to be_closed
    expect(spool.path).to be_nil
    expect(source).not_to be_closed
  end

  it 'discards the spool without displaying frames when the last IDAT checksum fails' do
    data = blob.dup
    data.setbyte(-13, data.getbyte(-13) ^ 1)
    expect { TerminalImage.encode(StringIO.new(data), size:) }.to raise_error(ChunkyPNG::CRCMismatch)

    spool = Tempfile.new(binmode: true)
    expect(Tempfile).to receive(:new).and_return(spool)
    expect do
      expect { TerminalImage.show(StringIO.new(data), size:) }.to raise_error(ChunkyPNG::CRCMismatch)
    end.not_to output.to_stdout
    expect(spool).to be_closed
    expect(spool.path).to be_nil
  end
end
