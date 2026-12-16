# frozen_string_literal: true

require 'bundler/gem_tasks'
require 'rspec/core/rake_task'

RSpec::Core::RakeTask.new(:spec)

desc 'Check Ruby lint and formatting with RuboCop'
task :lint do
  sh 'bundle exec rubocop lib exe/terminal_image bin/console Gemfile Rakefile Guardfile terminal_image.gemspec'
  sh 'bundle exec rubocop --only Lint,Layout spec'
end

task default: :spec
