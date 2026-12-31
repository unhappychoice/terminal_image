# frozen_string_literal: true

require 'fileutils'
require 'open3'
require 'tempfile'
require 'tmpdir'
require 'yaml'

RSpec.describe 'Release workflow' do
  let(:root) { File.expand_path('..', __dir__) }
  let(:workflow) { YAML.safe_load_file(File.join(root, '.github/workflows/release.yaml')) }
  let(:steps) { workflow.fetch('jobs').fetch('push').fetch('steps') }
  let(:version) { TerminalImage::VERSION }
  let(:script) { steps.find { |step| step['name'] == 'Verify release version and record notes' }.fetch('run') }

  it 'publishes only on tag pushes' do
    expect(workflow.fetch(true)).to eq('push' => { 'tags' => ['v*'] })
    publish_index = steps.index { |step| step.fetch('uses', '').start_with?('rubygems/release-gem@') }
    expect(steps.index { |step| step['run'] == script }).to be < publish_index
  end

  it 'pins every action to a full commit SHA' do
    actions = steps.filter_map { |step| step['uses'] }

    expect(actions).not_to be_empty
    expect(actions).to all(match(/@[0-9a-f]{40}\z/))
  end

  it 'writes the matching changelog section to the job summary' do
    Tempfile.create do |summary|
      output, status = verify_release("v#{version}", summary.path)

      expect(status).to be_success, output
      notes = summary.read
      expect(notes).to start_with("## [#{version}]\n")
      expect(notes.scan(/^## /).size).to eq(1)
    end
  end

  it 'rejects a tag that does not match the gem version' do
    Tempfile.create do |summary|
      output, status = verify_release("v#{version}-rc.1", summary.path)

      expect(status).not_to be_success
      expect(output).to include("Release tag must match the stable gem version v#{version}.")
      expect(summary.read).to be_empty
    end
  end

  it 'rejects a lockfile version that does not match the release tag' do
    with_checkout do |checkout|
      lockfile = File.read(File.join(root, 'Gemfile.lock'))
      mismatched_version = Gem::Version.new(version).bump
      lockfile = lockfile.sub("terminal_image (#{version})", "terminal_image (#{mismatched_version})")
      File.write(File.join(checkout, 'Gemfile.lock'), lockfile)

      Tempfile.create do |summary|
        output, status = verify_release("v#{version}", summary.path, checkout: checkout)

        expect(status).not_to be_success
        expect(output).to include("Gemfile.lock must record terminal_image #{version}.")
        expect(summary.read).to be_empty
      end
    end
  end

  (0..3).each do |spaces|
    context "a link definition with #{spaces} leading spaces" do
      let(:reference) { "#{' ' * spaces}[#{version}]: https://example.org/v#{version}\n" }

      it 'rejects a section containing only the reference and blank lines' do
        verify_changelog("## [#{version}]\n\n#{reference}") do |output, status, summary|
          expect(status).not_to be_success
          expect(output).to include("Empty changelog entry for #{version}.")
          expect(summary).to be_empty
        end
      end

      it 'preserves the release notes and reference in the job summary' do
        notes = "## [#{version}]\n\n- Fixed a bug.\n\n#{reference}"
        verify_changelog(notes) do |output, status, summary|
          expect(status).to be_success, output
          expect(summary).to eq(notes)
        end
      end
    end
  end

  def verify_changelog(notes)
    with_checkout do |checkout|
      File.write(File.join(checkout, 'CHANGELOG.md'), notes)
      Tempfile.create do |summary|
        output, status = verify_release("v#{version}", summary.path, checkout: checkout)
        yield output, status, summary.read
      end
    end
  end

  def with_checkout
    Dir.mktmpdir do |checkout|
      FileUtils.mkdir_p(File.join(checkout, 'lib/terminal_image'))
      %w[Gemfile Gemfile.lock CHANGELOG.md lib/terminal_image/version.rb].each do |path|
        FileUtils.cp(File.join(root, path), File.join(checkout, path))
      end
      yield checkout
    end
  end

  def verify_release(tag, summary_path, checkout: root)
    env = { 'GITHUB_REF_NAME' => tag, 'GITHUB_STEP_SUMMARY' => summary_path }
    Open3.capture2e(env, 'bash', '-e', '-c', script, chdir: checkout)
  end
end
