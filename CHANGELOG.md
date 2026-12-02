# Changelog

## [1.1.0]

- Added a 24-bit ANSI fallback when neither iTerm2 nor `img2sixel` is available. PNG files are decoded in Ruby, and other formats can be converted with ImageMagick.
- Raised the minimum Ruby version from 3.1 to 3.3.

## [1.0.0]

- Set the minimum Ruby version to 3.1.
- Changed `TerminalImage.encode` and `TerminalImage.encode_url` to return iTerm2 output without a trailing newline. `show` and `show_url` still print a newline.

## [0.3.0]

- Added `TerminalImage.encode_url` to return encoded terminal output for an image URL.

## [0.2.0]

- Added Sixel output through `img2sixel`.
- Added `TerminalImage.show_url` to display images from URLs and `TerminalImage.encode` to return encoded terminal output for a local image.

## [0.1.0]

- Initial release with `TerminalImage.show` for displaying local images inline in iTerm2.

[1.1.0]: https://github.com/unhappychoice/terminal_image/compare/v1.0.0...v1.1.0
[1.0.0]: https://github.com/unhappychoice/terminal_image/compare/v0.3.0...v1.0.0
[0.3.0]: https://github.com/unhappychoice/terminal_image/compare/v0.2.0...v0.3.0
[0.2.0]: https://github.com/unhappychoice/terminal_image/compare/v0.1.0...v0.2.0
[0.1.0]: https://github.com/unhappychoice/terminal_image/tree/v0.1.0
