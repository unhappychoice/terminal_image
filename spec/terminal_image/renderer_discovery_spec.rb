# frozen_string_literal: true

require 'tmpdir'

RSpec.describe TerminalImage, 'renderer discovery' do
  before do
    allow(ENV).to receive(:[]).and_call_original
    allow(ENV).to receive(:[]).with('PATHEXT').and_return(nil)
  end

  {
    'leading' => ['', 'missing', 'bin'],
    'interior' => ['missing', '', 'bin'],
    'trailing' => ['missing', ''],
    'only' => [''],
  }.each do |position, entries|
    it "finds a current-directory converter through the #{position} empty PATH entry" do
      with_converters do |directory|
        allow(ENV).to receive(:[]).with('PATH').and_return(entries.join(File::PATH_SEPARATOR))

        expect(described_class.send(:which, 'img2sixel')).to eq(File.join(directory, 'img2sixel'))
      end
    end
  end

  it 'prefers a converter in a directory listed before the empty PATH entry' do
    with_converters do
      allow(ENV).to receive(:[]).with('PATH').and_return(['bin', ''].join(File::PATH_SEPARATOR))

      expect(described_class.send(:which, 'img2sixel')).to eq(File.join('bin', 'img2sixel'))
    end
  end

  def with_converters
    Dir.mktmpdir do |directory|
      Dir.chdir(directory) do
        Dir.mkdir('bin')
        %w[img2sixel bin/img2sixel].each do |path|
          File.write(path, '')
          File.chmod(0o755, path)
        end
        yield Dir.pwd
      end
    end
  end
end
