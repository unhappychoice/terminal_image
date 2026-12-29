# Contributing

## Set up a development environment

Fork and clone the repository, then use the Ruby version in [.ruby-version](.ruby-version)
and the Bundler version under `BUNDLED WITH` in [Gemfile.lock](Gemfile.lock).
Install libsixel and make sure `img2sixel` is on your `PATH` for the sixel specs.
Install ImageMagick 7 and make sure `magick` is on your `PATH` for the conversion
specs. On Ubuntu x86-64, follow the ImageMagick install and `img2sixel` build
steps in the [test workflow](.github/workflows/test.yaml) to use the same
upstream releases as CI.

From the root of your clone, install the gem dependencies:

```sh
bundle install
```

## Run checks

Run the same test, lint, and build commands used by CI:

```sh
bundle exec rspec
bundle exec rake lint
bundle exec rake build
```

The `lint` task runs RuboCop on the library, CLI, and Ruby development and packaging files.
It also runs RuboCop's Lint, Layout, and Security cops on the RSpec suite.

Run `bundle exec rake format` to apply RuboCop's automatic layout corrections
to the same files, including specs. Run `bundle exec rake lint` afterward to
check for remaining offenses.

Install [ShellCheck](https://www.shellcheck.net/) and run `shellcheck bin/setup`
to lint the Bash setup script.
Install [shfmt](https://github.com/mvdan/sh) and run `shfmt -d bin/setup`
to check its formatting or `shfmt -w bin/setup` to apply fixes.

Install [actionlint](https://github.com/rhysd/actionlint) and run `actionlint`
from the repository root to check the GitHub Actions workflows.

Run `COVERAGE=true bundle exec rspec` with both image tools installed to apply
the same 98% minimum line coverage as CI and generate the report in `coverage/`.

## Open a pull request

Create a branch from `master` in your fork. Keep the change focused and add or
update specs when behavior changes. Run the checks above, push the branch to
your fork, and open a pull request against `unhappychoice/terminal_image:master`.
Describe what changed and list the checks you ran.

Please follow the [code of conduct](CODE_OF_CONDUCT.md).

## Release a gem

Update `lib/terminal_image/version.rb` and `Gemfile.lock` to the same version, and
add a `## [X.Y.Z]` section with release notes to `CHANGELOG.md`. A heading and
link references alone will fail the release check. After the version change merges
and CI passes, tag that commit as `vX.Y.Z` and push the tag. The release workflow
checks the version, records the matching changelog entry in the GitHub Actions
job summary, and builds and publishes the gem to RubyGems.org.
