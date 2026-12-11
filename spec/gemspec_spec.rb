# frozen_string_literal: true

RSpec.describe 'Gem metadata' do
  it 'requires a FastImage version with the public orientation reader' do
    gemspec = Gem::Specification.load(File.expand_path('../terminal_image.gemspec', __dir__))
    fastimage = gemspec.runtime_dependencies.find { |dependency| dependency.name == 'fastimage' }

    expect(fastimage.requirement).to eq(Gem::Requirement.new('>= 2.0.0'))
  end

  it 'links directly to the changelog' do
    gemspec = Gem::Specification.load(File.expand_path('../terminal_image.gemspec', __dir__))

    expect(gemspec.metadata.fetch('changelog_uri')).to eq(
      'https://github.com/unhappychoice/terminal_image/blob/master/CHANGELOG.md'
    )
  end
end
