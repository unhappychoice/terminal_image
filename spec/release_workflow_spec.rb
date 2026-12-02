# frozen_string_literal: true

require 'open3'
require 'yaml'

RSpec.describe 'Release workflow' do
  let(:root) { File.expand_path('..', __dir__) }
  let(:steps) do
    YAML.safe_load_file(File.join(root, '.github/workflows/release.yaml')).fetch('jobs').fetch('push').fetch('steps')
  end

  it 'pins every action to a full commit SHA' do
    actions = steps.filter_map { |step| step['uses'] }

    expect(actions).not_to be_empty
    expect(actions).to all(match(/@[0-9a-f]{40}\z/))
  end

  it 'runs the gem-release bump command with the frozen bundle' do
    script = steps.find { |step| step['name'] == 'Bump version' }.fetch('run')
    command = script.lines.find { |line| line.include?('gem bump') }.to_s.split

    expect(command.take(5)).to eq(%w[BUNDLE_FROZEN=true bundle exec gem bump])

    output, status = Bundler.with_unbundled_env do
      Open3.capture2e({ 'BUNDLE_FROZEN' => 'true' }, *command[1, 4], '--help', chdir: root)
    end
    expect(status).to be_success, output
    expect(output).to include('Bumps one, several, or all gems in this directory.')
  end
end
