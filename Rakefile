# frozen_string_literal: true

require 'bundler/gem_tasks'
require 'rspec/core/rake_task'

RSpec::Core::RakeTask.new(:spec)

ruby_targets = 'lib exe/terminal_image bin/console Gemfile Rakefile Guardfile terminal_image.gemspec'

desc 'Check Ruby lint and formatting with RuboCop'
task :lint do
  sh "bundle exec rubocop #{ruby_targets}"
  sh 'bundle exec rubocop --only Lint,Layout,Security spec'
end

desc 'Format Ruby sources and specs with RuboCop'
task :format do
  sh "bundle exec rubocop --fix-layout #{ruby_targets} spec"
end

task default: :spec
