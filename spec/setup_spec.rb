# frozen_string_literal: true

RSpec.describe 'bin/setup' do
  it 'starts with a Bash shebang and has executable permissions' do
    setup = File.expand_path('../bin/setup', __dir__)

    expect(File.open(setup, &:readline)).to eq("#!/usr/bin/env bash\n")
    expect(File.executable?(setup)).to be(true)
  end
end
