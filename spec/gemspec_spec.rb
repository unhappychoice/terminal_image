# frozen_string_literal: true

require 'fileutils'
require 'tmpdir'

RSpec.describe 'Gem metadata' do
  let(:source_root) { File.expand_path('..', __dir__) }
  let(:gemspec) { Gem::Specification.load(File.join(source_root, 'terminal_image.gemspec')) }

  it 'links directly to the changelog' do
    expect(gemspec.metadata.fetch('changelog_uri')).to eq(
      'https://github.com/unhappychoice/terminal_image/blob/master/CHANGELOG.md'
    )
  end

  it 'requires a FastImage version with the public orientation reader' do
    fastimage = gemspec.runtime_dependencies.find { |dependency| dependency.name == 'fastimage' }

    expect(fastimage.requirement).to eq(Gem::Requirement.new('>= 2.0.0'))
  end

  it 'requires a URI version that can decode proxy credentials' do
    uri = gemspec.runtime_dependencies.find { |dependency| dependency.name == 'uri' }

    expect(uri).not_to be_nil
    expect(uri.requirement).not_to be_satisfied_by(Gem::Version.new('0.11.1'))
    expect(uri.requirement).to be_satisfied_by(Gem::Version.new('0.12.0'))
  end

  it 'includes runtime and documentation files and excludes development files' do
    expect(gemspec.files).to include(
      'lib/terminal_image.rb', 'lib/terminal_image/imagemagick/policy.xml', 'exe/terminal_image',
      'README.md', 'CHANGELOG.md', 'LICENSE.txt', 'docs/getting-started.md', 'images/example.png', 'images/sample.png'
    )
    expect(gemspec.files.grep(%r{\A(?:\.github|bin|spec)/})).to be_empty
  end

  it 'loads the same manifest from a source tree without Git metadata' do
    Dir.mktmpdir do |directory|
      entries = %w[.github docs exe images lib spec CHANGELOG.md LICENSE.txt README.md terminal_image.gemspec]
      FileUtils.cp_r(entries.map { |entry| File.join(source_root, entry) }, directory)

      copied_gemspec = Gem::Specification.load(File.join(directory, 'terminal_image.gemspec'))

      expect(copied_gemspec.files).to eq(gemspec.files)
    end
  end
end
