# TerminalImage

[![CI](https://github.com/unhappychoice/terminal_image/actions/workflows/test.yaml/badge.svg?branch=master)](https://github.com/unhappychoice/terminal_image/actions/workflows/test.yaml)
[![Gem Version](https://badge.fury.io/rb/terminal_image.svg)](https://badge.fury.io/rb/terminal_image)
[![Code Climate](https://codeclimate.com/github/unhappychoice/terminal_image/badges/gpa.svg)](https://codeclimate.com/github/unhappychoice/terminal_image)
[![codecov](https://codecov.io/gh/unhappychoice/terminal_image/branch/master/graph/badge.svg)](https://codecov.io/gh/unhappychoice/terminal_image)
[![Libraries.io dependency status for GitHub repo](https://img.shields.io/librariesio/github/unhappychoice/terminal_image.svg)](https://libraries.io/github/unhappychoice/terminal_image)
![](http://ruby-gem-downloads-badge.herokuapp.com/terminal_image?type=total)
![GitHub](https://img.shields.io/github/license/unhappychoice/terminal_image.svg)

TerminalImage is a Ruby library that lets developers preview images from local files or trusted HTTP(S) URLs directly in the terminal.

TerminalImage supports [iTerm2](https://iterm2.com/index.html), sixel via [libsixel](https://github.com/saitoha/libsixel), and 24-bit ANSI colors (see [Fallback](#fallback)). Support for [Kitty](#kitty) is unreleased.

![](./images/example.png)

## Features

- Display local images and images from HTTP(S) URLs from Ruby, or return the encoded preview as a string.
- Automatically select iTerm2, Sixel via `img2sixel`, or 24-bit ANSI output. The current source also supports Kitty for PNG images.
- Use the unreleased command-line tool to preview images from the shell. The current source can fit previews within a specified number of terminal columns and rows from Ruby or the command line.

## Installation

To install from [RubyGems](https://rubygems.org/gems/terminal_image), add this line to your application's Gemfile. RubyGems version `1.1.0` does not support Kitty.

```ruby
gem 'terminal_image'
```

For sixel output, install [libsixel's `img2sixel` command](https://github.com/saitoha/libsixel#install) on the host running Ruby.

### Install from Git

To use features marked as unreleased in this README, install from `master` with this Git dependency
in your Gemfile and run `bundle install`.

```ruby
gem 'terminal_image', github: 'unhappychoice/terminal_image', branch: 'master'
```

## Quick start

With Ruby 3.3 or later, install the published gem and display a local PNG. This example works with version `1.1.0`.
Replace `path/to/image.png` with the path to your image.

```sh
gem install terminal_image
ruby -r terminal_image -e 'File.open(ARGV.fetch(0), "rb") { |image| TerminalImage.show(image) }' path/to/image.png
```

When using Sixel with version `1.1.0`, choose a trusted file path without spaces
or shell metacharacters. This release passes the path unquoted to the shell
when running `img2sixel`, even if you quote the argument in the command above.
For paths containing spaces, [install from Git](#install-from-git) and use
`bundle exec ruby` with a quoted path such as `"my image.png"`. The Git version
passes the open file to `img2sixel` through standard input.

## Usage

See the [getting started guide](docs/getting-started.md) for a first walkthrough.

### Command line

The CLI is unreleased. Run it from a checkout of `master` with Git, Ruby 3.3 or
later, and Bundler 4.1. The checkout and the published gem share version
`1.1.0`, so installing a gem built from the checkout can overwrite the release.

```sh
git clone --branch master https://github.com/unhappychoice/terminal_image.git
cd terminal_image
bundle install
```

From the checkout root, pass one or more local image paths or trusted HTTP(S)
URLs. Local paths must point to regular files. Symlinks to regular files work too.

```sh
bundle exec exe/terminal_image --help
bundle exec exe/terminal_image --size 40x12 images/sample.png
bundle exec exe/terminal_image --size 40x12 images/*.png
bundle exec exe/terminal_image https://raw.githubusercontent.com/unhappychoice/terminal_image/master/images/sample.png
```

The command writes previews to stdout in argument order. With multiple inputs,
it labels each preview and applies `--size` to each image separately. If an
input fails, the command reports the error on stderr, continues with the
remaining inputs, and exits with status 1 after the batch.

### Ruby

```ruby
# Print a local image
File.open('your-image-path.png', 'rb') { |image| TerminalImage.show(image) }

# Print image from a trusted URL
TerminalImage.show_url('https://raw.githubusercontent.com/unhappychoice/terminal_image/master/images/sample.png')

# Get the encoded string for a local image
string = File.open('your-image-path.png', 'rb') { |image| TerminalImage.encode(image) }

# Get encoded string ready to be displayed from a trusted URL
string = TerminalImage.encode_url('https://raw.githubusercontent.com/unhappychoice/terminal_image/master/images/sample.png')
```

Pass only trusted URLs to `TerminalImage.show_url` and `TerminalImage.encode_url`. Both methods make network requests from the calling process before inspecting the image, so they can reach destinations accessible only from that host.

If your application accepts untrusted URLs, use a downloader that enforces your destination policy before sending the initial request and before following each redirect. Pass the downloaded file to `TerminalImage.show` or `TerminalImage.encode`. Validating the image response alone cannot enforce the destination policy because the request has already been sent.

With the unreleased version from [Git](#install-from-git), the iTerm2 backend raises
`TerminalImage::InvalidImage` from `encode`, `show`, and their URL variants
(a subclass of `TerminalImage::UnsupportedFormat`) when the image width or height
cannot be determined. In that case, `show` and `show_url` write nothing to stdout.

With the unreleased version from [Git](#install-from-git), iTerm2 and Kitty
raise `TerminalImage::ImageTooLarge` if the string returned by `encode` or
`encode_url` would exceed 10 MiB, including Base64 data and protocol framing.
Use `show` or `show_url` to stream larger previews. The download limits below
still apply to URL inputs.

#### Download limits on master

These limits require [installing from Git](#install-from-git). Both URL methods
follow up to 64 redirects. They raise `ArgumentError` for redirect loops, a 65th
redirect, HTTPS-to-HTTP redirects, or embedded credentials in the initial URL
or any redirect target. A `206 Partial Content` response raises `IOError`.
Use a trusted URL that serves the complete image.

Both URL methods allow 30 seconds for the entire download, including redirects.
Pass `download_timeout: 10` to set a different deadline in seconds. The value must
be finite and positive and at most 2,147,483,647 seconds. If the deadline expires, the methods raise
`Timeout::Error` before rendering.

Each HTTP(S) download has a 10 MiB body limit, including any redirect bodies read along the way.
For each chunked HTTP response, a separate 10 MiB limit applies to the combined size of
chunk-size lines (including extensions) and trailer lines.
Exceeding either limit raises `TerminalImage::ImageTooLarge` before rendering.

The HTTP parser (`net-http` 0.11.1) also limits each chunk-size or trailer line
to 1 MiB. If a line exceeds this limit while the framing budget still has room,
both URL methods raise `Net::HTTPBadResponse` (`response line too long`).

### Preview dimensions

Preview dimensions are unreleased. Use the [Git installation](#install-from-git).

Pass `--size COLSxROWS` on the command line or `size: [columns, rows]` to any of the
four Ruby methods. Both limits must be positive integers. For example:

```ruby
File.open('screenshot.png', 'rb') { |file| TerminalImage.show(file, size: [40, 12]) }
```

Sized previews fit within both limits, preserve the aspect ratio to the nearest pixel,
and only scale down. ANSI uses two image pixel rows per terminal row and also respects
the detected terminal width. Native graphics use pixel dimensions reported by the terminal.
If that information is unavailable, a sized preview uses ANSI with the format requirements
described in [Fallback](#fallback).

For Sixel output, TerminalImage checks source dimensions before resizing or running
`img2sixel` for formats including PNG, GIF, JPEG, and BMP. If the detected width × height
exceeds 50 million pixels, it raises `TerminalImage::ImageTooLarge` even when
the requested preview is small. Resize the source image first. For GIFs, the
limit applies to the logical canvas, which can be larger than the first frame.

## Configuration

Configure TerminalImage through Ruby arguments, CLI options, and environment
variables. There is no TerminalImage configuration file. The following settings
apply to the [Git version](#install-from-git).

- Check [renderer selection](docs/usage.md#renderer-selection) to see how terminal
  variables and `PATH` affect output or use `sixel:` to override automatic selection.
- Set [preview dimensions](#preview-dimensions) with `size:` in Ruby or `--size` on the command line.
- Configure a [proxy](docs/usage.md#proxy-settings) for URL downloads with
  `http_proxy`, `https_proxy`, and `no_proxy`.
- Change the [download deadline](#download-limits-on-master) with `download_timeout:` in Ruby.

## Kitty

Kitty support is unreleased. Use the [Git installation](#install-from-git) to enable it.

PNG images use the [Kitty graphics protocol](https://sw.kovidgoyal.net/kitty/graphics-protocol/) automatically when `TERM=xterm-kitty` and neither `TMUX` nor `STY` is set to a nonempty value, even when `TERM_PROGRAM=iTerm.app`. The PNG is sent inline without external tools and is resized in Ruby when it exceeds a requested size.
When Kitty resizes a PNG locally, a source image over 50 million pixels (width × height) raises
`TerminalImage::ImageTooLarge` before decoding.
Local PNG decoding checks a 32 MiB budget per pass for two filter reconstruction rows and
up to three source rows (current, previous, and deferred Average or Paeth). When
downsampling columns in a multi-row pass, the budget includes
an extra scanline for the Up filter. Exceeding this budget raises `TerminalImage::ImageTooLarge`
before inflating image data.

## Fallback

The unreleased `sixel:` keyword for all four methods requires [installing from Git](#install-from-git).
For a known destination, pass `sixel: false` to select ANSI
or `sixel: true` to select sixel when `img2sixel` is available, with ANSI as the fallback.
With the default settings, both versions try iTerm2 when `TERM_PROGRAM` is `iTerm.app`,
then sixel if `img2sixel` is available, then ANSI. The unreleased version tries Kitty
before iTerm2 for PNG images under the conditions above.

With the unreleased version from [Git](#install-from-git), Sixel conversions have a 10-second deadline.
`show` and `show_url` stream output from `img2sixel` to stdout without a byte limit.
A conversion failure or timeout can leave a partial preview on screen and raise
`TerminalImage::ConversionError`.

To avoid printing a partial preview, use `encode` or `encode_url` and print the returned string
only after conversion succeeds. Both methods raise `TerminalImage::ImageTooLarge` if the encoded
Sixel string would exceed 10 MiB.

ANSI output uses 24-bit ("truecolor") colors.
Each character cell represents two vertically adjacent pixels. When the top pixel is visible, an upper half block (`▀`)
uses the top pixel as its foreground color and the bottom pixel as its background color if the bottom pixel is visible.
When only the bottom pixel is visible, a lower half block (`▄`) uses the bottom pixel as its foreground color.
When neither pixel is visible, the cell is a space. Pixels with alpha below 128 (on a 0–255 scale) use the
terminal's default background.
The image is scaled down to the terminal width (`IO.console`, then `$COLUMNS`, then 80 columns) and is never scaled up.
The ANSI fallback raises `TerminalImage::ImageTooLarge` if the source image exceeds 50 million pixels (width × height)
before resizing, even if the resized image would fit.

With the unreleased version from [Git](#install-from-git), PNG decoding for ANSI uses the same
scanline budget as Kitty resizing. For interlaced (Adam7) PNGs, ANSI rendering and
Kitty resizing also limit the fitted pixel array to 32 MiB (4,194,304 pixels at
8 bytes per slot). Larger previews raise `TerminalImage::ImageTooLarge` before
allocation. Use a smaller `size:` or `--size` to reduce the preview.
When using ANSI, `encode` and `encode_url` raise `TerminalImage::ImageTooLarge` if the encoded
string would exceed 10 MiB, including escape sequences and newlines.
ANSI `show` streams non-interlaced PNGs, so malformed image data can raise after some rows have been written.

Supported formats:

- **PNG** is decoded in Ruby without external tools. Version `1.1.0` decodes the image with
  [chunky_png](https://github.com/wvanbergen/chunky_png). The current source decodes PNG scanlines
  incrementally, including for resized previews.
- **JPEG, GIF, and WebP** are converted to PNG with the [ImageMagick](https://imagemagick.org/) CLI
  (`magick`, or `convert` for ImageMagick 6) when it is installed. Only the first frame of an animated image is shown.
  Without ImageMagick they raise `TerminalImage::UnsupportedFormat`, a subclass of `TerminalImage::UnsupportedTerminal`.

For other non-PNG inputs, version `1.1.0` checks the image dimensions, then lets ImageMagick
detect the format and attempt conversion. Formats such as BMP may work depending on your ImageMagick installation.

The unreleased version from [Git](#install-from-git) accepts only PNG, JPEG, GIF, and WebP for ANSI output.
If you upgrade from `1.1.0`, other formats raise `TerminalImage::UnsupportedFormat` before conversion,
even if ImageMagick can read them.

With the unreleased version from [Git](#install-from-git), ImageMagick conversion has these safeguards:

- Conversion raises `TerminalImage::UnsupportedFormat` when the bundled security policy cannot be
  verified, including on Windows and when a per-user ImageMagick policy is configured.
- Each ImageMagick version probe has a 2-second deadline. A version probe that times out is treated as
  unavailable. Policy verification has the same deadline.
- Conversion has a 10-second deadline and raises `TerminalImage::ConversionTimeout`, a subclass of
  `TerminalImage::UnsupportedFormat`, if the deadline expires.

## Contributing

Bug reports and pull requests are welcome on GitHub at https://github.com/unhappychoice/terminal_image. This project is intended to be a safe, welcoming space for collaboration, and contributors are expected to adhere to the [Contributor Covenant](http://contributor-covenant.org) code of conduct.

## License

The gem is available as open source under the terms of the [MIT License](https://opensource.org/licenses/MIT).

## Code of Conduct

Everyone interacting in the TerminalImage project’s codebases, issue trackers, chat rooms and mailing lists is expected to follow the [code of conduct](https://github.com/unhappychoice/terminal_image/blob/master/CODE_OF_CONDUCT.md).

## Author

[@unhappychoice](https://unhappychoice.com)
