# frozen_string_literal: true

require 'terminal_image'
require 'timeout'
require 'tmpdir'

RSpec.describe TerminalImage::SixelEncoder do
  context 'when img2sixel stalls' do
    around do |example|
      Dir.mktmpdir do |directory|
        @converter = File.join(directory, 'img2sixel')
        @pid_file = File.join(directory, 'pid')
        example.run
      end
    end

    before do
      stub_const('TerminalImage::SixelEncoder::CONVERSION_TIMEOUT', 1)
      allow(TerminalImage::Renderer).to receive(:which).with('img2sixel').and_return(@converter)
    end

    {
      'before writing output' => '',
      'after writing partial output' => "STDOUT.syswrite('partial')",
      'after closing stdout' => 'STDOUT.close'
    }.each do |scenario, action|
      %i[encode show].each do |method|
        it "times out and reaps the child for #{method} #{scenario}" do
          File.write(@converter, <<~RUBY)
            #!#{RbConfig.ruby}
            File.write(#{@pid_file.inspect}, Process.pid)
            #{action}
            sleep 5
          RUBY
          File.chmod(0o755, @converter)

          expected_output = method == :show && action.include?('partial') ? 'partial' : ''
          expect do
            File.open('spec/files/sample.png', 'rb') do |file|
              file.pos = 4
              expect do
                Timeout.timeout(3) { TerminalImage.public_send(method, file, sixel: true) }
              end.to raise_error(TerminalImage::ConversionError, /img2sixel conversion timed out/)
              expect(file.pos).to eq(4)
            end
          end.to output(expected_output).to_stdout

          pid = Integer(File.read(@pid_file))
          expect { Process.kill(0, pid) }.to raise_error(Errno::ESRCH)
        end
      end
    end
  end

  [nil, [2, 1]].each do |size|
    context "with preview size #{size.inspect}" do
      let(:options) { size ? { sixel: true, size: size } : { sixel: true } }
      let(:gif_path) { 'spec/files/looping.gif' }

      before do
        allow(TerminalImage::PreviewSize).to receive(:cell_pixels).and_return([8, 16])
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
