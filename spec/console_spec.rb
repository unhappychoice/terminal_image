# frozen_string_literal: true

require 'open3'

RSpec.describe 'bin/console' do
  it 'starts IRB with TerminalImage loaded' do
    input = "puts TerminalImage.name\nexit\n"
    output, error, status = Open3.capture3(
      { 'IRBRC' => File::NULL }, RbConfig.ruby, 'bin/console',
      stdin_data: input, chdir: File.expand_path('..', __dir__)
    )

    expect(status).to be_success, error
    expect(output.lines.map(&:strip)).to include('TerminalImage')
  end
end
