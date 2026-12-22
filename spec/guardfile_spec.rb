# frozen_string_literal: true

require 'guard'
require 'guard/dsl'

RSpec.describe 'Guardfile' do
  let(:ruby_files) { %w[exe/terminal_image bin/console Gemfile Rakefile Guardfile terminal_image.gemspec] }
  let(:spec_options) { %w[--only Lint,Layout,Security] }
  let(:checks) { [] }
  let(:plugins) { Guard.state.session.plugins.all.grep(Guard::RuboCop) }

  before do
    allow(Guard).to receive(:state).and_return(Guard::Internals::State.new({}))
    Guard::Dsl.new.instance_eval(File.read('Guardfile'), 'Guardfile')
    allow(Guard::UI).to receive(:info)
    allow(Guard::RuboCop::Runner).to receive(:new) do |options|
      runner = instance_double(Guard::RuboCop::Runner, failed_paths: [])
      allow(runner).to receive(:run) do |paths|
        checks << [options[:cli], paths.map { |path| Pathname(path).relative_path_from(Pathname.pwd).to_s }]
        true
      end
      runner
    end
  end

  def modify(*files)
    plugins.each do |plugin|
      paths = Guard::Watcher.match_files(plugin, files)
      plugin.run_on_modifications(paths) unless paths.empty?
    end
  end

  it 'runs the two CI lint scopes separately on startup' do
    plugins.each(&:start)
    expect(checks).to contain_exactly([nil, ['lib', *ruby_files]], [spec_options, ['spec']])
  end

  it 'checks only changed targets and restricts specs to Lint, Layout, and Security' do
    sources = ['lib/terminal_image/version.rb', *ruby_files]
    specs = %w[spec/cli_spec.rb spec/spec_helper.rb]
    modify(*sources, *specs, 'bin/setup', 'README.md')
    expect(checks).to contain_exactly([nil, sources], [spec_options, specs])
  end

  it 'rechecks both scopes separately when the root configuration changes' do
    modify('.rubocop.yml')
    expect(checks).to contain_exactly([nil, ['lib', *ruby_files]], [spec_options, ['spec']])
  end

  it 'limits nested configuration changes to the affected targets' do
    modify('bin/.rubocop.yml', 'spec/terminal_image/.rubocop_todo.yml')
    expect(checks).to contain_exactly([nil, ['bin/console']], [spec_options, ['spec/terminal_image']])
  end
end
