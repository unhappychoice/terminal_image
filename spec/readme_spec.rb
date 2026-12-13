# frozen_string_literal: true

RSpec.describe 'README release guidance' do
  subject(:readme) { File.read(File.expand_path('../README.md', __dir__)) }

  let(:git_link) { /\]\(#install-from-git\)/ }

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
end
