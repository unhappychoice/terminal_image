# frozen_string_literal: true

# A sample Guardfile
# More info at https://github.com/guard/guard#readme

## Uncomment and set this to only include directories you want to watch
# directories %w(app lib config test spec features) \
#  .select{|d| Dir.exist?(d) ? d : UI.warning("Directory #{d} does not exist")}

## Note: if you are using the `directories` clause above and you are not
## watching the project directory ('.'), then you will want to move
## the Guardfile to a watched dir and symlink it back, e.g.
#
#  $ mkdir config
#  $ mv Guardfile config/
#  $ ln -s config/Guardfile .
#
# and, you'll have to watch "config/Guardfile" instead of "Guardfile"

# NOTE: The cmd option is now required due to the increasing number of ways
#       rspec may be run, below are examples of the most common uses.
#  * bundler: 'bundle exec rspec'
#  * bundler binstubs: 'bin/rspec'
#  * spring: 'bin/rspec' (This will use spring if running and you have
#                          installed the spring binstubs per the docs)
#  * zeus: 'zeus rspec' (requires the server to be started separately)
#  * 'just' rspec: 'rspec'

guard :rspec, cmd: 'bundle exec rspec' do
  require 'guard/rspec/dsl'
  dsl = Guard::RSpec::Dsl.new(self)

  # Feel free to open issues for suggestions and improvements

  # RSpec files
  rspec = dsl.rspec
  watch(rspec.spec_helper) { rspec.spec_dir }
  watch(rspec.spec_support) { rspec.spec_dir }
  watch(rspec.spec_files)

  # Ruby files
  ruby = dsl.ruby
  dsl.watch_spec_files_for(ruby.lib_files)
end

require 'guard/rubocop'
require 'tempfile'

module ::Guard
  class ScopedRuboCop < RuboCop
    def run_all
      run_on_modifications(options.fetch(:targets))
    end
  end
end

ruby_files = %w[exe/terminal_image bin/console Gemfile Rakefile Guardfile terminal_image.gemspec]
ruby_targets = ['lib', *ruby_files]
config = /\A\.rubocop(?:_todo)?\.yml\z/

guard :scoped_rubocop, targets: ruby_targets do
  watch(%r{\Alib/.+\.rb\z})
  ruby_files.each { |path| watch(path) }
  watch(config) { ruby_targets }
  watch(%r{\A(exe|bin)/\.rubocop(?:_todo)?\.yml\z}) { |m| ruby_files.grep(%r{\A#{m[1]}/}) }
  watch(%r{\Alib/(?:.+/)?\.rubocop(?:_todo)?\.yml\z}) { |m| File.dirname(m[0]) }
end

guard :scoped_rubocop, targets: ['spec'], cli: %w[--only Lint,Layout,Security] do
  watch(%r{\Aspec/.+\.rb\z})
  watch(config) { 'spec' }
  watch(%r{\Aspec/(?:.+/)?\.rubocop(?:_todo)?\.yml\z}) { |m| File.dirname(m[0]) }
end
