# frozen_string_literal: true

RSpec.describe 'README' do
  subject(:readme) { File.read(File.expand_path('../README.md', __dir__)) }

  let(:git_link) { /\]\(#install-from-git\)/ }

  it 'runs the unreleased CLI from the checkout without installing a local gem' do
    cli = readme[/^### Command line\n.*?(?=^### )/m]
    expect(cli).to include('bundle install', 'bundle exec exe/terminal_image --help',
                           'bundle exec exe/terminal_image --size 40x12 images/sample.png')
    expect(cli).not_to match(/^gem (build|install) |^terminal_image /)
  end

  it 'uses binary file blocks for both local Ruby examples' do
    examples = readme[/^### Ruby\n.*?^```$/m]
    expect(examples).to include(
      "File.open('your-image-path.png', 'rb') { |image| TerminalImage.show(image) }",
      "string = File.open('your-image-path.png', 'rb') { |image| TerminalImage.encode(image) }"
    )
  end

  it 'links to the master dependency from each source-only behavior' do
    git_install = readme[/^### Install from Git\n.*?(?=^## )/m]
    expect(git_install).to include("github: 'unhappychoice/terminal_image', branch: 'master'")

    paragraphs = readme.split("\n\n")
    expect(paragraphs.find { |paragraph| paragraph.include?('TerminalImage::InvalidImage') }).to match(git_link)
    expect(paragraphs.find { |paragraph| paragraph.include?('`sixel:` keyword') }).to match(git_link)
    expect(paragraphs.find { |paragraph| paragraph.include?('ImageMagick conversion has') }).to match(git_link)

    download_limits = readme[/^#### Download limits on master\n.*?(?=^### )/m]
    expect(download_limits).to match(git_link)
    expect(download_limits).to include('10 MiB', 'download_timeout:', 'redirect bodies')
  end

  it 'distinguishes ANSI format detection in 1.1.0 from the unreleased format restriction' do
    paragraphs = readme.split("\n\n")
    released = paragraphs.find { |paragraph| paragraph.include?('detect the format') }
    unreleased = paragraphs.find { |paragraph| paragraph.include?('accepts only PNG') }

    expect(released).to include('`1.1.0`', 'image dimensions', 'ImageMagick', 'attempt conversion')
    expect(unreleased).to match(git_link)
    expect(unreleased).to include('PNG, JPEG, GIF, and WebP', 'ANSI output', '`TerminalImage::UnsupportedFormat`')
  end

  it 'labels the ANSI encoded output limit as unreleased' do
    ansi_limits = readme.split("\n\n").find { |paragraph| paragraph.include?('PNG decoding for ANSI') }
    expect(ansi_limits).to start_with('With the unreleased version from [Git](#install-from-git)')
    expect(ansi_limits).to include('`encode` and `encode_url`', '10 MiB', 'including escape sequences and newlines')
  end
end
