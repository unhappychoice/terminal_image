# Getting started

TerminalImage is a Ruby library for displaying images in a terminal. You need
Ruby 3.3 or newer.

## Install the gem

For a standalone script, install TerminalImage from RubyGems:

```sh
gem install terminal_image
```

If your project uses Bundler, add `gem 'terminal_image'` to its Gemfile and run
`bundle install` instead.

## Display a local PNG

From the root of a TerminalImage checkout, save this script as `preview.rb`.
It uses the PNG in the repository as input.

```ruby
require 'terminal_image'

File.open('images/sample.png', 'rb') do |image|
  TerminalImage.show(image)
end
```

Run `ruby preview.rb` in your terminal. If you installed the gem through a
Gemfile, run `bundle exec ruby preview.rb` from that project and point the
script at a PNG in your project. The image appears in the terminal. To display
another PNG, replace `images/sample.png` with its path.

## Display a PNG from a URL

Once the local example works, keep the `require` and replace the `File.open`
block with `TerminalImage.show_url('https://example.com/image.png')`, using
the URL of a PNG you can access. Run the script again to download and display
the image.

See the [usage reference](usage.md) for CLI options, Ruby methods, and renderer
settings. For the code paths behind these examples, see the
[architecture guide](architecture.md).

See [Troubleshooting](troubleshooting.md) for help with installation and rendering errors.
