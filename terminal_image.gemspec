# frozen_string_literal: true

lib = File.expand_path('lib', __dir__)
$LOAD_PATH.unshift(lib) unless $LOAD_PATH.include?(lib)
require 'terminal_image/version'

Gem::Specification.new do |spec|
  spec.name                  = 'terminal_image'
  spec.version               = TerminalImage::VERSION
  spec.required_ruby_version = '>= 3.3'
  spec.authors               = ['Yuji Ueki']
  spec.email                 = ['unhappychoice@gmail.com']
  spec.summary               = 'Display images on terminal'
  spec.description           = 'Displays images on terminal'
  spec.homepage              = 'https://github.com/unhappychoice/terminal_image'
  spec.license               = 'MIT'

  spec.metadata['homepage_uri']          = spec.homepage
  spec.metadata['source_code_uri']       = 'https://github.com/unhappychoice/terminal_image'
  spec.metadata['changelog_uri']         = "#{spec.homepage}/blob/master/CHANGELOG.md"
  spec.metadata['rubygems_mfa_required'] = 'true'

  spec.files = Dir.glob(
    %w[
      lib/**/*.rb lib/terminal_image/imagemagick/policy.xml
      README.md CHANGELOG.md LICENSE.txt docs/**/*.md images/*.png
    ],
    base: __dir__
  )
  spec.bindir        = 'exe'
  spec.executables   = ['terminal_image']
  spec.require_paths = ['lib']

  spec.add_dependency 'base64', '~> 0.3'
  spec.add_dependency 'chunky_png', '~> 1.4'
  spec.add_dependency 'fastimage', '>= 2.0.0'
  spec.add_dependency 'net-http', '>= 0.10', '< 0.12'
  spec.add_dependency 'uri', '>= 0.12.0'
end
