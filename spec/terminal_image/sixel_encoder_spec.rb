# frozen_string_literal: true

require 'terminal_image'
require 'timeout'

RSpec.describe TerminalImage::SixelEncoder do
  [nil, [2, 1]].each do |size|
    context "with preview size #{size.inspect}" do
      let(:options) { size ? { sixel: true, size: size } : { sixel: true } }
      let(:gif_path) { 'spec/files/looping.gif' }

      before do
        allow(TerminalImage::PreviewSize).to receive(:cell_pixels).and_return([8, 16])
      end

      it 'encodes a PNG within the source raster limit' do
        output = File.open('spec/files/sample.png', 'rb') { |png| TerminalImage.encode(png, **options) }

        expect(output).to match(/\A\eP[^\e]+\e\\\n?\z/)
      end

      it 'encodes a single frame from an infinitely looping GIF' do
        output = Timeout.timeout(5) do
          File.open(gif_path, 'rb') { |gif| TerminalImage.encode(gif, **options) }
        end

        expect(output).to match(/\A\eP[^\e]+\e\\\n?\z/)
      end

      it 'shows a single frame from an infinitely looping GIF' do
        expect do
          Timeout.timeout(5) do
            File.open(gif_path, 'rb') { |gif| TerminalImage.show(gif, **options) }
          end
        end.to output(/\A\eP[^\e]+\e\\\n\z/).to_stdout
      end
    end
  end
end
