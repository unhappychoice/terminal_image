# frozen_string_literal: true

require 'stringio'
require 'terminal_image/iterm2_encoder'

RSpec.describe TerminalImage::Iterm2Encoder do
  [4096, 4097].each do |short_read_size|
    it "preserves PNG bytes when reads return at most #{short_read_size} bytes" do
      data = File.binread('images/sample.png')
      input = StringIO.new(data)
      allow(input).to receive(:read).and_wrap_original do |read, length|
        expect(length).to be_between(1, 48 * 1024)
        read.call([length, short_read_size].min)
      end
      expected = "\e]1337;File=inline=1;width=388px;height=400px:#{Base64.strict_encode64(data)}\a"

      expect(described_class.encode(input)).to eq(expected)

      output = StringIO.new
      described_class.show(input, output)
      expect(output.string).to eq("#{expected}\n")
    end
  end

  context 'with explicit dimensions' do
    let(:path) { 'spec/files/sample.png' }
    let(:frame) do
      payload = Base64.strict_encode64(File.binread(path))
      "\e]1337;File=inline=1;width=5px;height=8px:#{payload}\a"
    end

    before { expect(FastImage).not_to receive(:size) }

    it 'encodes the whole image from a partially read file with explicit dimensions' do
      File.open(path, 'rb') do |file|
        file.read(8)

        expect(described_class.encode(file, [5, 8])).to eq(frame)
      end
    end

    it 'streams the whole image from a partially read file with explicit dimensions' do
      File.open(path, 'rb') do |file|
        file.read(8)
        output = StringIO.new

        described_class.show(file, output, [5, 8])

        expect(output.string).to eq("#{frame}\n")
      end
    end
  end
end
