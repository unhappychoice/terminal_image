# Architecture

Start with [`lib/terminal_image.rb`](https://github.com/unhappychoice/terminal_image/blob/master/lib/terminal_image.rb) for the Ruby
API and rendering dispatch. For the command line, start with
[`exe/terminal_image`](https://github.com/unhappychoice/terminal_image/blob/master/exe/terminal_image), which accepts one or more local
file paths or HTTP(S) URLs. It dispatches each input in argument order, opening
local files for `TerminalImage.show` and passing URLs to `TerminalImage.show_url`.

The CLI reports input failures on stderr. For a single input, it exits with
status 0 on success or 1 on failure. In a batch, it continues processing the
remaining inputs after a failure and exits with status 0 if all inputs succeeded
or 1 if any input failed, even when other previews succeeded.
See the [command-line usage reference](usage.md#command-line) for labels and
separators.

## From input to terminal output

The local methods take an open image file. The URL methods use
[`URLDownload`](https://github.com/unhappychoice/terminal_image/blob/master/lib/terminal_image/url_download.rb) to fetch the image into
a temporary file, then rewind it and pass it to the same local methods.
`show` and `show_url` write to stdout. `encode` and `encode_url` return the
encoded string.

With the default `sixel: nil`, the renderer selects the first applicable backend
as its initial choice:

| Backend | Selected when | Where to read |
| --- | --- | --- |
| Kitty | The image is a PNG, `TERM` is `xterm-kitty`, and `TMUX` and `STY` are unset or empty | [`KittyEncoder`](https://github.com/unhappychoice/terminal_image/blob/master/lib/terminal_image/kitty_encoder.rb) emits Base64 frames. `show` writes each frame as it is generated, while `encode` collects the frames into a string. |
| iTerm2 | `TERM_PROGRAM` is `iTerm.app` | [`Iterm2Encoder`](https://github.com/unhappychoice/terminal_image/blob/master/lib/terminal_image/iterm2_encoder.rb) reads the image dimensions and streams the inline Base64 sequence for `show` or returns it as a string for `encode`. |
| Sixel | `img2sixel` is executable on `PATH` | [`SixelEncoder`](https://github.com/unhappychoice/terminal_image/blob/master/lib/terminal_image/sixel_encoder.rb) passes the image to `img2sixel` on stdin. `show` and `show_url` write and flush chunks to stdout as the converter runs. `encode` and `encode_url` collect the converter's output and return it as a string on success. |
| ANSI | None of the preceding checks match | [`AnsiEncoder`](https://github.com/unhappychoice/terminal_image/blob/master/lib/terminal_image/ansi_encoder.rb) decodes PNG and renders pairs of pixel rows as truecolor terminal cells. [`PngConverter`](https://github.com/unhappychoice/terminal_image/blob/master/lib/terminal_image/png_converter.rb) uses ImageMagick to convert other formats first. |

[`Renderer#with_preview`](https://github.com/unhappychoice/terminal_image/blob/master/lib/terminal_image/renderer.rb#L33) validates
`size` before selecting a backend. If it selects Kitty, iTerm2, or Sixel
and no size was requested, it passes the file directly to the backend's
`show` or `encode` method without querying the terminal dimensions.

For a sized preview on one of these backends, the renderer calls
[`PreviewSize.pixel_bounds(size)`](https://github.com/unhappychoice/terminal_image/blob/master/lib/terminal_image/preview_size.rb#L13)
to convert the requested columns and rows to pixel bounds. If both bounds
are positive, the renderer calls `prepare(file, bounds, retain_output:)` on
the selected backend. It passes `true` for `encode` and `encode_url` and
`false` for `show` and `show_url`. The backend yields the input and any
arguments to `show` or `encode`.
Otherwise the renderer falls back to ANSI, even when `sixel: true` selected Sixel.

Whether selected initially or as a fallback, `AnsiBackend.prepare` receives
the original file and the requested size in terminal cells (or `nil` for an
unsized preview). The renderer passes the image type as `type:`. Kitty
selection and ANSI preparation share one lazy type check per preview,
even when the type is unknown.

[`PreviewSize.fit`](https://github.com/unhappychoice/terminal_image/blob/master/lib/terminal_image/preview_size.rb#L29) preserves the
image's aspect ratio when shrinking it to fit the bounds. Each backend uses
the fitted dimensions differently:

- [`KittyEncoder.prepare`](https://github.com/unhappychoice/terminal_image/blob/master/lib/terminal_image/kitty_encoder.rb#L16) keeps
  the original PNG if it fits. When the image needs to shrink,
  [`KittyEncoder.with_resized_png`](https://github.com/unhappychoice/terminal_image/blob/master/lib/terminal_image/kitty_encoder.rb#L45)
  computes the fitted dimensions. For non-interlaced PNGs,
  [`PngPreviewWriter.spool`](https://github.com/unhappychoice/terminal_image/blob/master/lib/terminal_image/png_preview_writer.rb#L12)
  compresses fitted rows into a temporary PNG and rewinds the completed file
  before Kitty sends the first frame. For Adam7 PNGs,
  [`PngPreviewDecoder.decode`](https://github.com/unhappychoice/terminal_image/blob/master/lib/terminal_image/png_preview_decoder.rb)
  builds a fitted raster that Kitty encodes as a PNG in memory.
- [`Iterm2Encoder.prepare`](https://github.com/unhappychoice/terminal_image/blob/master/lib/terminal_image/iterm2_encoder.rb#L13) keeps
  the original image data and supplies the fitted dimensions for the inline
  image header.
- [`SixelEncoder::Backend#prepare`](https://github.com/unhappychoice/terminal_image/blob/master/lib/terminal_image/sixel_encoder.rb#L25)
  yields the file and pixel bounds for a sized preview. During `show` or
  `encode`, [`SixelEncoder.render`](https://github.com/unhappychoice/terminal_image/blob/master/lib/terminal_image/sixel_encoder.rb#L72)
  reads the source dimensions and asks the backend to fit them within the
  bounds. It passes `-w` and `-h` to `img2sixel` only when the image needs to shrink.
- [`AnsiBackend.prepare`](https://github.com/unhappychoice/terminal_image/blob/master/lib/terminal_image/ansi_encoder.rb#L130) caps
  the requested columns at the terminal width and allows two pixel rows per
  requested terminal row. It passes those bounds to the converter for
  supported non-PNG inputs and hands the PNG and bounds to the encoder.
  Both `show` and `encode` use
  [`AnsiEncoder.each_row_pair`](https://github.com/unhappychoice/terminal_image/blob/master/lib/terminal_image/ansi_encoder.rb#L51)
  to fit the PNG with `PreviewSize.fit` and group decoded rows in pairs, even
  when only the terminal width sets the bounds.

The Sixel encoder checks the converter's exit status after reading its output.
If the converter emits partial output and then exits unsuccessfully, `show`
and `show_url` can raise `TerminalImage::ConversionError` after they have already
written bytes to stdout.

## PNG decoding and resizing

ANSI PNG decoding and Kitty PNG resizing both use
[`BoundedPngDatastream`](https://github.com/unhappychoice/terminal_image/blob/master/lib/terminal_image/bounded_png_datastream.rb) to
limit inflated scanline data.
[`PngDownsampler`](https://github.com/unhappychoice/terminal_image/blob/master/lib/terminal_image/png_downsampler.rb)
decodes supported non-interlaced and Adam7 PNGs scanline by scanline, including
ANSI previews that already fit. For PNGs with a 16-bit grayscale or truecolor
transparency key, the decoder compares the original 16-bit samples.

For non-interlaced PNGs, ANSI consumes rows in pairs and Kitty compresses
each row as it arrives. Neither needs a full output raster in memory. Kitty
needs temporary storage for the entire compressed preview PNG. `PngPreviewWriter.spool`
uses a `Tempfile.create` block to close and remove the file when `show` or
`encode` returns or raises.

When `retain_output` is true, Kitty passes
[`Base64Payload.check_raw_size`](https://github.com/unhappychoice/terminal_image/blob/master/lib/terminal_image/base64_payload.rb)
to the writer. Before writing each compressed chunk, the writer checks
whether the PNG so far, including the pending chunk and end marker, would
exceed 10 MiB after Base64 encoding. If so, it raises `TerminalImage::ImageTooLarge`
without decoding the remaining rows. Kitty also checks the complete frames
as it appends them to the output string, since protocol headers and delimiters
count toward the same limit.

For resized Adam7 previews, ANSI streams rows in pairs when every sampled
source row has an odd zero-based index. The final pass contains every column
of those rows. A late decoding error can leave completed lines on stdout.
For other Adam7 previews, ANSI assembles an output-sized raster in memory.
Kitty always assembles this raster when resizing Adam7 PNGs and holds the
encoded PNG in a `StringIO` for framing.

## Where to look for tests

- [`spec/terminal_image_spec.rb`](https://github.com/unhappychoice/terminal_image/blob/master/spec/terminal_image_spec.rb) covers the Ruby API, backend selection, and URL downloads.
- [`spec/cli_spec.rb`](https://github.com/unhappychoice/terminal_image/blob/master/spec/cli_spec.rb) exercises the executable in a subprocess.
- [`spec/terminal_image/preview_size_spec.rb`](https://github.com/unhappychoice/terminal_image/blob/master/spec/terminal_image/preview_size_spec.rb) covers sized previews and ANSI fallback.
- [`spec/terminal_image/`](https://github.com/unhappychoice/terminal_image/tree/master/spec/terminal_image/) contains the encoder and converter specs.

See [Contributing](https://github.com/unhappychoice/terminal_image/blob/master/CONTRIBUTING.md) for setup and check commands.
