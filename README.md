# TerminalImage

[![CI](https://github.com/unhappychoice/terminal_image/actions/workflows/test.yaml/badge.svg?branch=master)](https://github.com/unhappychoice/terminal_image/actions/workflows/test.yaml)
[![Gem Version](https://badge.fury.io/rb/terminal_image.svg)](https://badge.fury.io/rb/terminal_image)
[![Code Climate](https://codeclimate.com/github/unhappychoice/terminal_image/badges/gpa.svg)](https://codeclimate.com/github/unhappychoice/terminal_image)
[![codecov](https://codecov.io/gh/unhappychoice/terminal_image/branch/master/graph/badge.svg)](https://codecov.io/gh/unhappychoice/terminal_image)
[![Libraries.io dependency status for GitHub repo](https://img.shields.io/librariesio/github/unhappychoice/terminal_image.svg)](https://libraries.io/github/unhappychoice/terminal_image)
![](http://ruby-gem-downloads-badge.herokuapp.com/terminal_image?type=total)
![GitHub](https://img.shields.io/github/license/unhappychoice/terminal_image.svg)

TerminalImage is a library to show images on terminals. 
TerminalImage supports [iTerm2](https://iterm2.com/index.html), [Kitty](https://sw.kovidgoyal.net/kitty/graphics-protocol/) for PNG images, and terminals with [libsixel](https://github.com/saitoha/libsixel) installed.
When none of these backends apply, images fall back to 24-bit ANSI colors (see [Fallback](#fallback)).

![](./images/example.png)

## Installation

Add this line to your application's Gemfile:

```ruby
gem 'terminal_image'
```

For Sixel output, install `libsixel`'s `img2sixel` command following https://github.com/saitoha/libsixel#install

## Usage

```ruby
# Print image by File object
TerminalImage.show(File.open('your-image-path.png'))

# Print image from a trusted URL
TerminalImage.show_url('https://raw.githubusercontent.com/unhappychoice/terminal_image/master/images/sample.png')

# Get encoded string ready to be displayed 
string = TerminalImage.encode(File.open('your-image-path.png'))

# Get encoded string ready to be displayed from a trusted URL
string = TerminalImage.encode_url('https://raw.githubusercontent.com/unhappychoice/terminal_image/master/images/sample.png')
```

Pass only trusted URLs to `TerminalImage.show_url` and `TerminalImage.encode_url`. Both methods make network requests from the calling process before inspecting the image, so they can reach destinations accessible only from that host.

If your application accepts untrusted URLs, use a downloader that enforces your destination policy before sending the initial request and before following each redirect. Pass the downloaded file to `TerminalImage.show` or `TerminalImage.encode`. Validating the image response alone cannot enforce the destination policy because the request has already been sent.

## Kitty

PNG images use Kitty graphics automatically when `TERM=xterm-kitty` and neither `TMUX` nor `STY` is set to a nonempty value. The original PNG is sent inline without external tools.
Non-PNG images and sessions inside tmux or GNU Screen use the existing backends.

## Fallback

When iTerm2 and Kitty do not apply and `img2sixel` is not installed, images are drawn with 24-bit ("truecolor") ANSI colors.
Each character cell is an upper half block (`▀`): the foreground color is one pixel and the background color is the pixel below it.
The image is scaled down to the terminal width (`IO.console`, then `$COLUMNS`, then 80 columns) and is never scaled up.
Transparent pixels keep the terminal's default background.

Supported formats:

- **PNG** is decoded with the pure-Ruby [chunky_png](https://github.com/wvanbergen/chunky_png) gem and needs nothing else.
- **Other formats** (JPEG, GIF, WebP, ...) are converted to PNG with the [ImageMagick](https://imagemagick.org/) CLI
  (`magick`, or `convert` for ImageMagick 6) when it is installed. Only the first frame of an animated image is shown.
  Without ImageMagick they raise `TerminalImage::UnsupportedFormat`, a subclass of `TerminalImage::UnsupportedTerminal`.

## Contributing

Bug reports and pull requests are welcome on GitHub at https://github.com/unhappychoice/terminal_image. This project is intended to be a safe, welcoming space for collaboration, and contributors are expected to adhere to the [Contributor Covenant](http://contributor-covenant.org) code of conduct.

## License

The gem is available as open source under the terms of the [MIT License](https://opensource.org/licenses/MIT).

## Code of Conduct

Everyone interacting in the TerminalImage project’s codebases, issue trackers, chat rooms and mailing lists is expected to follow the [code of conduct](https://github.com/unhappychoice/terminal_image/blob/master/CODE_OF_CONDUCT.md).

## Author

[@unhappychoice](https://unhappychoice.com)
