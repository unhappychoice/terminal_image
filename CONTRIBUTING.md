# Contributing

## Set up a development environment

Fork and clone the repository, then use the Ruby version in [.ruby-version](.ruby-version)
and the Bundler version under `BUNDLED WITH` in [Gemfile.lock](Gemfile.lock).
Install libsixel and make sure `img2sixel` is on your `PATH` for the sixel specs.
ImageMagick is also required to run the GIF conversion spec against a real
`magick` or `convert` executable. On Ubuntu, install `libsixel-bin` and `imagemagick`.

From the root of your clone, install the gem dependencies:

```sh
bundle install
```

## Run checks

Run the same test, lint, and build commands used by CI:

```sh
bundle exec rspec
bundle exec rubocop lib
bundle exec rake build
```

Run `COVERAGE=true bundle exec rspec` with both image tools installed to apply
the same 98% minimum line coverage as CI and generate the report in `coverage/`.

## Open a pull request

Create a branch from `master` in your fork. Keep the change focused and add or
update specs when behavior changes. Run the checks above, push the branch to
your fork, and open a pull request against `unhappychoice/terminal_image:master`.
Describe what changed and list the checks you ran.

Please follow the [code of conduct](CODE_OF_CONDUCT.md).
