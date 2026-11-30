# Contributing

## Set up a development environment

Fork and clone the repository, then use the Ruby version in [.ruby-version](.ruby-version)
and the Bundler version under `BUNDLED WITH` in [Gemfile.lock](Gemfile.lock).
Install libsixel and make sure `img2sixel` is on your `PATH` for the sixel specs.
On Ubuntu, install the `libsixel-bin` package. Install ImageMagick if you want
to run the GIF conversion spec against a real `magick` or `convert` executable.

From the root of your clone, install the gem dependencies:

```sh
bundle install
```

## Run checks

Run the same test and lint commands used by CI:

```sh
bundle exec rspec
bundle exec rubocop lib
```

## Open a pull request

Create a branch from `master` in your fork. Keep the change focused and add or
update specs when behavior changes. Run the checks above, push the branch to
your fork, and open a pull request against `unhappychoice/terminal_image:master`.
Describe what changed and list the checks you ran.

Please follow the [code of conduct](CODE_OF_CONDUCT.md).
