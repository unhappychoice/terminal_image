# frozen_string_literal: true

require 'stringio'
require 'terminal_image/kitty_encoder'

RSpec.describe TerminalImage::KittyEncoder do
  it 'sends the original PNG bytes' do
    png = File.binread('spec/files/sample.png')
    output = described_class.encode(StringIO.new(png))
    payloads = output.scan(/\e_G[^;]+;([^\e]*)\e\\/).flatten

    expect(Base64.strict_decode64(payloads.join)).to eq(png)
  end

  it 'marks a single full chunk as final' do
    data = 'a' * 3072

    expect(described_class.encode(StringIO.new(data))).to eq("\e_Ga=T,f=100,t=d,q=2,m=0;#{'YWFh' * 1024}\e\\")
  end

  it 'reads bounded chunks and marks the last full chunk as final' do
    data = ('a' * 3072) + ('b' * 3072)
    file = StringIO.new(data)
    expect(file).to receive(:read).with(3072).at_least(:twice).and_call_original

    expect(described_class.encode(file)).to eq(
      "\e_Ga=T,f=100,t=d,q=2,m=1;#{'YWFh' * 1024}\e\\" \
      "\e_Gm=0;#{'YmJi' * 1024}\e\\"
    )
  end

  it 'continues across full chunks and marks only the last chunk as final' do
    output = described_class.encode(StringIO.new('a' * 6145))
    full_payload = 'YWFh' * 1024

    expect(output).to eq(
      "\e_Ga=T,f=100,t=d,q=2,m=1;#{full_payload}\e\\" \
      "\e_Gm=1;#{full_payload}\e\\" \
      "\e_Gm=0;YQ==\e\\"
    )
  end
end
