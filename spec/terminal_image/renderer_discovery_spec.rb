# frozen_string_literal: true

require 'tmpdir'

RSpec.describe TerminalImage, 'renderer discovery' do
  around do |example|
    previous_pathext = ENV['PATHEXT']
    ENV['PATHEXT'] = example.metadata[:pathext]
    example.run
  ensure
    ENV['PATHEXT'] = previous_pathext
  end

  before { allow(ENV).to receive(:[]).and_call_original }

  ['.EXE;.BAT', ''].each do |pathext|
    it "finds unsuffixed converters on POSIX with PATHEXT=#{pathext.inspect}", pathext: pathext do
      allow(Gem).to receive(:win_platform?).and_return(false)

      with_converters do |directory|
        allow(ENV).to receive(:[]).with('PATH').and_return(directory)

        %w[img2sixel magick convert].each do |command|
          write_executable(command)
          expect(TerminalImage::Renderer.which(command)).to eq(File.join(directory, command))
        end
      end
    end
  end

  it 'searches PATHEXT suffixes in order on Windows', pathext: '.BAT;.EXE' do
    allow(Gem).to receive(:win_platform?).and_return(true)

    with_converters do |directory|
      allow(ENV).to receive(:[]).with('PATH').and_return(directory)
      %w[img2sixel.EXE img2sixel.BAT].each { |path| write_executable(path) }

      expect(TerminalImage::Renderer.which('img2sixel')).to eq(File.join(directory, 'img2sixel.BAT'))
    end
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

        expect(TerminalImage::Renderer.which('img2sixel')).to eq(File.join(directory, 'img2sixel'))
      end
    end
  end

  it 'ignores a current-directory converter when PATH is unset' do
    with_converters do
      allow(ENV).to receive(:[]).with('PATH').and_return(nil)

      expect(TerminalImage::Renderer.which('img2sixel')).to be_nil
    end
  end

  it 'prefers a converter in a directory listed before the empty PATH entry' do
    with_converters do
      allow(ENV).to receive(:[]).with('PATH').and_return(['bin', ''].join(File::PATH_SEPARATOR))

      allow(File).to receive(:executable?).and_call_original
      expect(File).not_to receive(:executable?).with(File.join(Dir.pwd, 'img2sixel'))
      expect(TerminalImage::Renderer.which('img2sixel')).to eq(File.join('bin', 'img2sixel'))
    end
  end

  it 'keeps searching when a renderer predicate rejects the first executable' do
    with_converters do |directory|
      allow(ENV).to receive(:[]).with('PATH').and_return(['bin', ''].join(File::PATH_SEPARATOR))

      selected = TerminalImage::Renderer.which('img2sixel') { |path| File.absolute_path?(path) }
      expect(selected).to eq(File.join(directory, 'img2sixel'))
    end
  end

  it 'stops probing ImageMagick candidates once the policy is verified' do
    with_converters do |directory|
      %w[magick bin/magick convert].each { |path| write_executable(path) }
      allow(ENV).to receive(:[]).with('PATH').and_return(['', 'bin'].join(File::PATH_SEPARATOR))
      first = File.join(directory, 'magick')
      expect(TerminalImage::PngConverter).to receive(:validated_image_magick?).with(first).once.and_return(true)
      expect(TerminalImage::ImageMagickPolicy).to receive(:with_verified_policy).once.and_yield({})

      selected = TerminalImage::PngConverter.send(:with_verified_converter) { |_command, path| path }
      expect(selected).to eq(first)
    end
  end

  it 'probes a current-directory ImageMagick candidate before accepting a later one' do
    with_converters do |directory|
      current = File.join(directory, 'convert')
      later = File.join('bin', 'convert')
      [current, later].each { |path| write_executable(path) }
      allow(ENV).to receive(:[]).with('PATH').and_return(['', 'bin'].join(File::PATH_SEPARATOR))
      expect(TerminalImage::PngConverter).to receive(:validated_image_magick?).with(current)
                                                                              .ordered.and_return(false)
      expect(TerminalImage::PngConverter).to receive(:validated_image_magick?).with(later)
                                                                              .ordered.and_return(true)

      expect { |block| TerminalImage::PngConverter.send(:image_magick_command, &block) }
        .to yield_successive_args(['convert', later])
    end
  end

  def with_converters
    Dir.mktmpdir do |directory|
      Dir.chdir(directory) do
        Dir.mkdir('bin')
        %w[img2sixel bin/img2sixel].each { |path| write_executable(path) }
        yield Dir.pwd
      end
    end
  end

  def write_executable(path)
    File.write(path, '')
    File.chmod(0o755, path)
  end
end
