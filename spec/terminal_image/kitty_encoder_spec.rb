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

  %i[encode show].each do |method|
    it "preserves the PNG and frame boundaries across short reads in #{method}" do
      png = File.binread('images/sample.png')
      input = StringIO.new(png)
      allow(input).to receive(:read).and_wrap_original do |read, length|
        expect(length).to be_between(1, 3072)
        read.call([length, 1024].min)
      end

      output = if method == :show
                 StringIO.new.tap { |stream| described_class.show(input, stream) }.string
               else
                 described_class.encode(input)
               end
      flags, payloads = output.scan(/\e_G[^;]*m=([01]);([^\e]+)\e\\/).transpose

      expect(payloads.size).to be > 1
      expect(payloads.map(&:bytesize)).to all(be <= 4096)
      expect(flags).to eq(Array.new(payloads.size - 1, '1') + ['0'])
      expect(payloads[0...-1]).to all(match(/\A[^=]+\z/))
      expect(Base64.strict_decode64(payloads.join)).to eq(png)
    end
  end

  it 'preserves PNG bytes and IO encoding when transcoding is enabled' do
    path = 'spec/files/sample.png'
    binary_output = File.open(path, 'rb') { |file| described_class.encode(file) }

    File.open(path, 'r:ISO-8859-1:UTF-8') do |file|
      output = described_class.encode(file)
      payloads = output.scan(/\e_G[^;]+;([^\e]*)\e\\/).flatten

      expect(Base64.strict_decode64(payloads.join)).to eq(File.binread(path))
      expect(output).to eq(binary_output)
      expect([file.external_encoding, file.internal_encoding]).to eq([Encoding::ISO_8859_1, Encoding::UTF_8])
    end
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
