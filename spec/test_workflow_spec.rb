# frozen_string_literal: true

require 'rake'
require 'yaml'

RSpec.describe 'GitHub Actions test workflow' do
  subject(:workflow) { YAML.safe_load_file(File.expand_path('../.github/workflows/test.yaml', __dir__), aliases: true) }

  let(:jobs) { workflow.fetch('jobs') }
  let(:lint_job) { jobs.fetch('lint') }
  let(:test_job) { jobs.fetch('test') }
  let(:libsixel_build) do
    test_job.fetch('steps').find { |step| step['name'] == 'Build img2sixel from the maintained upstream release' }
  end
  let(:ruby_matrix) { test_job.fetch('strategy').fetch('matrix').fetch('ruby') }
  let(:coverage_job) { jobs.fetch('coverage') }
  let(:push_only) { "github.event_name == 'push' && github.ref == 'refs/heads/master'" }

  it 'runs the same Ruby lint task as local development' do
    expect(lint_job['if']).to be_nil
    expect(lint_job.fetch('steps')).to include(a_hash_including('run' => 'bundle exec rake lint'))
  end

  it 'formats the same Ruby files it lints and limits spec checks to Lint, Layout, and Security' do
    targets = 'lib exe/terminal_image bin/console Gemfile Rakefile Guardfile terminal_image.gemspec'
    context = Object.new.extend(Rake::DSL)
    allow(context).to receive(:sh)

    Rake.with_application do
      context.instance_eval(File.read(File.expand_path('../Rakefile', __dir__)))
      Rake::Task[:lint].invoke
      expect(context).to have_received(:sh).twice
      expect(context).to have_received(:sh).with("bundle exec rubocop #{targets}")
      expect(context).to have_received(:sh).with('bundle exec rubocop --only Lint,Layout,Security spec')

      Rake::Task[:format].invoke
    end

    expect(context).to have_received(:sh).with("bundle exec rubocop --fix-layout #{targets} spec")
  end

  it 'lints the Bash setup script with ShellCheck' do
    steps = jobs.fetch('lint').fetch('steps')

    expect(steps).to include(a_hash_including('run' => 'shellcheck bin/setup'))
  end

  it 'pins every action to a full commit SHA' do
    actions = jobs.values.flat_map { |job| job.fetch('steps').filter_map { |step| step['uses'] } }

    expect(actions).not_to be_empty
    expect(actions).to all(match(/@[0-9a-f]{40}\z/))
  end

  it 'disables Git credential persistence in every test workflow job' do
    jobs.each_value do |job|
      expect(job.fetch('steps')).to include(a_hash_including(
                                              'uses' => a_string_starting_with('actions/checkout@'),
                                              'with' => a_hash_including('persist-credentials' => false)
                                            ))
    end
  end

  it 'restores the actionlint archive before running actionlint' do
    steps = lint_job.fetch('steps')
    cache = steps.find { |step| step['name'] == 'Cache actionlint archive' }

    expect(cache.fetch('uses')).to start_with('actions/cache@')
    expect(cache.fetch('with')).to include(
      'path' => '${{ runner.temp }}/actionlint_${{ env.ACTIONLINT_VERSION }}_linux_amd64.tar.gz',
      'key' => 'actionlint-${{ runner.arch }}-${{ env.ACTIONLINT_SHA256 }}'
    )
    expect(steps.index(cache)).to be < steps.index { |step| step['name'] == 'Run actionlint' }
  end

  it 'downloads actionlint only on cache misses and verifies it on every run' do
    check = lint_job.fetch('steps').find { |step| step['name'] == 'Run actionlint' }
    script = check.fetch('run')

    expect(lint_job.fetch('env')).to include(
      'ACTIONLINT_VERSION' => a_string_matching(/\A\d+\.\d+\.\d+\z/),
      'ACTIONLINT_SHA256' => a_string_matching(/\A[0-9a-f]{64}\z/)
    )
    expect(check).not_to have_key('if')
    expect(script).to match(%r{if \[\[ ! -f "\$RUNNER_TEMP/\$archive" \]\]; then\s+curl .*?^fi\n.*sha256sum --check}m)
    expect(script.lines.last.strip).to eq('"$RUNNER_TEMP/actionlint"')
  end

  it 'uses the locked Bundler version and caches gems for lint and test jobs' do
    jobs.values_at('lint', 'test').each do |job|
      expect(job.fetch('steps')).to include(a_hash_including(
                                              'uses' => a_string_starting_with('ruby/setup-ruby@'),
                                              'with' => a_hash_including('bundler' => 'Gemfile.lock',
                                                                         'bundler-cache' => true)
                                            ))
      expect(job.fetch('steps')).not_to include(a_hash_including('run' => 'gem install bundler'))
      expect(job.fetch('steps')).not_to include(a_hash_including('run' => a_string_starting_with('bundle install')))
    end
  end

  it 'runs the Ruby test matrix on pull requests with read-only permissions' do
    expect(workflow.fetch(true).fetch('pull_request').fetch('branches')).to eq(['master'])
    expect(test_job['if']).to be_nil
    rspec_step = a_hash_including('run' => 'bundle exec rspec', 'env' => a_hash_including('COVERAGE' => true))
    expect(test_job.fetch('steps')).to include(rspec_step)
    expect(workflow.fetch('permissions')).to eq('contents' => 'read')
    expect(jobs.fetch('lint')).not_to have_key('permissions')
    expect(test_job).not_to have_key('permissions')
  end

  it 'includes the development Ruby in the test matrix' do
    development_ruby = File.read(File.expand_path('../.ruby-version', __dir__)).strip

    expect(ruby_matrix).to include(development_ruby)
  end

  it 'runs the Ruby test matrix without Redis' do
    expect(test_job.fetch('services', {})).not_to have_key('redis')
  end

  it 'shares the ImageMagick archive across Ruby versions before installation' do
    steps = test_job.fetch('steps')
    cache = steps.find { |step| step['name'] == 'Cache ImageMagick archive' }
    install = steps.find { |step| step['name'] == 'Install ImageMagick 7' }

    expect(cache.fetch('uses')).to start_with('actions/cache@')
    expect(cache.fetch('with')).to include(
      'path' => '${{ runner.temp }}/ImageMagick-${{ env.IMAGEMAGICK_VERSION }}-portable-Q16-linux-x64.tar.xz',
      'key' => 'imagemagick-${{ runner.arch }}-${{ env.IMAGEMAGICK_SHA256 }}'
    )
    expect(steps.index(cache)).to be < steps.index(install)
    expect(install.fetch('working-directory')).to eq('${{ runner.temp }}')
  end

  it 'downloads ImageMagick 7 only on cache misses and verifies it before every test run' do
    steps = test_job.fetch('steps')
    install = steps.find { |step| step['name'] == 'Install ImageMagick 7' }
    script = install.fetch('run')

    expect(test_job.fetch('env')).to include(
      'IMAGEMAGICK_VERSION' => a_string_matching(/\A7\.\d+\.\d+-\d+\z/),
      'IMAGEMAGICK_SHA256' => a_string_matching(/\A[0-9a-f]{64}\z/)
    )
    expect(install).not_to have_key('if')
    expect(script).to match(/if \[\[ ! -f "\$archive" \]\]; then\s+curl --retry 2 --fail .*?^fi\n.*sha256sum --check/m)
    expect(script).to include('magick" -version', '>> "$GITHUB_PATH"')
    expect(steps.index(install)).to be < steps.index { |step| step['run'] == 'bundle exec rspec' }
  end

  it 'retries transient libsixel download failures and verifies the archive' do
    expect(test_job.fetch('env').fetch('LIBSIXEL_SHA256')).to match(/\A[0-9a-f]{64}\z/)
    expect(libsixel_build.fetch('run')).to include('curl --retry 2 --fail', 'sha256sum --check')
  end

  it 'builds libsixel only on cache misses and verifies img2sixel on every run' do
    steps = test_job.fetch('steps')
    cache = steps.find { |step| step['id'] == 'libsixel' }
    verify = steps.find { |step| step['name'] == 'Verify img2sixel and add it to PATH' }

    expect(cache.fetch('uses')).to start_with('actions/cache@')
    expect(cache.fetch('with')).to include(
      'path' => '${{ runner.temp }}/libsixel',
      'key' => 'libsixel-ubuntu-24.04-${{ runner.arch }}-${{ env.LIBSIXEL_SHA256 }}'
    )
    expect(steps.index(cache)).to be < steps.index(libsixel_build)
    expect(libsixel_build.fetch('if')).to eq("steps.libsixel.outputs.cache-hit != 'true'")
    expect(steps.index(libsixel_build)).to be < steps.index(verify)
    expect(verify).not_to have_key('if')
    expect(verify.fetch('run')).to include('img2sixel" --version', 'img2sixel $LIBSIXEL_VERSION', '>> "$GITHUB_PATH"')
    expect(steps.index(verify)).to be < steps.index { |step| step['run'] == 'bundle exec rspec' }
  end

  it 'builds the gem in the Ruby test matrix' do
    build_step = test_job.fetch('steps').find { |step| step['run'] == 'bundle exec rake build' }

    expect(build_step).to be_a(Hash)
    expect(build_step).not_to have_key('if')
  end

  it 'reports line coverage from the RSpec report on pull requests and master pushes' do
    steps = test_job.fetch('steps')
    report = steps.find { |step| step['name'] == 'Report line coverage' }
    rspec = steps.find { |step| step['run'] == 'bundle exec rspec' }

    expect(report).to be_a(Hash)
    expect(report).not_to have_key('if')
    expect(steps.index(report)).to be > steps.index(rspec)
    expect(report.fetch('run')).to include('coverage/coverage.xml', '>> "$GITHUB_STEP_SUMMARY"')
  end

  it 'covers each supported Ruby release line with a pinned patch version' do
    %w[3.3 3.4 4.0 4.1].each do |release_line|
      expect(ruby_matrix).to include(a_string_matching(/\A#{Regexp.escape(release_line)}\.\d+\z/))
    end
  end

  it 'restricts Codecov OIDC authentication to the master push coverage job' do
    expect(workflow.fetch(true).fetch('push').fetch('branches')).to eq(['master'])
    expect(coverage_job).to include('if' => push_only, 'needs' => 'test')
    expect(coverage_job.fetch('permissions')).to eq('contents' => 'read', 'id-token' => 'write')

    upload = coverage_job.fetch('steps').find { |step| step.fetch('uses', '').start_with?('codecov/codecov-action@') }
    expect(upload.fetch('with')).to include('use_oidc' => true, 'files' => 'coverage/coverage.xml')
    expect(upload.fetch('with')).not_to have_key('token')
    expect(workflow.to_s).not_to include('CODECOV_TOKEN')
  end

  it 'passes each Ruby coverage report to the corresponding upload job' do
    save = artifact_step(test_job, 'upload')
    download = artifact_step(coverage_job, 'download')

    expect(coverage_job.fetch('strategy')).to eq(test_job.fetch('strategy'))
    expect(save.fetch('if')).to eq(push_only)
    expect(save.fetch('with')).to include('path' => 'coverage/coverage.xml', 'if-no-files-found' => 'error')
    expect(download.fetch('with')).to include('name' => save.fetch('with').fetch('name'), 'path' => 'coverage')
    expect(download.fetch('with').fetch('name')).to include('${{ matrix.ruby }}')
  end

  def artifact_step(job, direction)
    job.fetch('steps').find { |step| step.fetch('uses', '').start_with?("actions/#{direction}-artifact@") }
  end
end
