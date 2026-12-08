# frozen_string_literal: true

RSpec.describe TerminalImage::Iterm2Encoder do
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
