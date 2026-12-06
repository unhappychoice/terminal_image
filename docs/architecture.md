# Architecture

Start with [`lib/terminal_image.rb`](../lib/terminal_image.rb) for the Ruby
API and rendering dispatch. For the command line, start with
[`exe/terminal_image`](../exe/terminal_image), which parses a single path or
HTTP(S) URL and calls `TerminalImage.show` or `TerminalImage.show_url`.

## From input to terminal output

The local methods take an open image file. The URL methods use
[`URLDownload`](../lib/terminal_image/url_download.rb) to fetch the image into
a temporary file, then rewind it and pass it to the same local methods.
`show` and `show_url` write to stdout. `encode` and `encode_url` return the
encoded string. The CLI reports errors on stderr and exits with status 1.

With the default `sixel: nil`, the renderer selects the first applicable backend
as its initial choice:

| Backend | Selected when | Where to read |
| --- | --- | --- |
| Kitty | The image is a PNG, `TERM` is `xterm-kitty`, and `TMUX` and `STY` are unset or empty | [`KittyEncoder`](../lib/terminal_image/kitty_encoder.rb) emits Base64 frames. `show` writes each frame as it is generated, while `encode` collects the frames into a string. |
| iTerm2 | `TERM_PROGRAM` is `iTerm.app` | [`Iterm2Encoder`](../lib/terminal_image/iterm2_encoder.rb) reads the image dimensions and streams the inline Base64 sequence for `show` or returns it as a string for `encode`. |
| Sixel | `img2sixel` is executable on `PATH` | [`SixelEncoder`](../lib/terminal_image/sixel_encoder.rb) passes the image to `img2sixel` on stdin. `show` and `show_url` write and flush chunks to stdout as the converter runs. `encode` and `encode_url` collect the converter's output and return it as a string on success. |
| ANSI | None of the preceding checks match | [`AnsiEncoder`](../lib/terminal_image/ansi_encoder.rb) decodes PNG and renders pairs of pixel rows as truecolor terminal cells. [`PngConverter`](../lib/terminal_image/png_converter.rb) uses ImageMagick to convert other formats first. |

For a sized preview, [`PreviewSize.prepare`](../lib/terminal_image/preview_size.rb)
runs after initial backend selection. If terminal cell pixel dimensions are
unavailable, it switches Kitty, iTerm2, or Sixel to ANSI and passes the requested
cell bounds to the ANSI renderer. This also applies when `sixel: true` selects
Sixel explicitly. Unsized previews use the initially selected backend.

The Sixel encoder checks the converter's exit status after reading its output.
If the converter emits partial output and then exits unsuccessfully, `show`
and `show_url` can raise `TerminalImage::ConversionError` after they have already
written bytes to stdout.

The ANSI path uses [`BoundedPngDatastream`](../lib/terminal_image/bounded_png_datastream.rb)
to limit the inflated scanline data before ChunkyPNG builds the raster.

## Where to look for tests

- [`spec/terminal_image_spec.rb`](../spec/terminal_image_spec.rb) covers the Ruby API, backend selection, and URL downloads.
- [`spec/cli_spec.rb`](../spec/cli_spec.rb) exercises the executable in a subprocess.
- [`spec/terminal_image/`](../spec/terminal_image/) contains the encoder and converter specs.

See [Contributing](../CONTRIBUTING.md) for setup and check commands.
