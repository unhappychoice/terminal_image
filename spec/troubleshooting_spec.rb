# frozen_string_literal: true

RSpec.describe 'Troubleshooting release guidance' do
  subject(:guide) { File.read(File.expand_path('../docs/troubleshooting.md', __dir__)) }

  it 'separates the published Sixel workaround from the unreleased ANSI override' do
    paragraphs = guide.split("\n\n")
    workaround = paragraphs.find { |paragraph| paragraph.include?('`1.1.0`') && paragraph.include?('`img2sixel`') }
    expect(workaround).to include('`PATH`')
    expect(workaround).not_to include('sixel: false')

    override = paragraphs.find { |paragraph| paragraph.include?('`sixel: false`') }
    expect(override).to include('unreleased', 'README.md#install-from-git)')
  end
end
