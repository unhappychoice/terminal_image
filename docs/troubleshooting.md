# FAQ and troubleshooting

## Why is `terminal_image` missing after I install the gem?

The RubyGems release `1.1.0` includes only the Ruby API. To try the unreleased
CLI, [clone the repository](https://github.com/unhappychoice/terminal_image/blob/master/README.md#command-line)
and run `bundle install` from the checkout root. In the same directory, run
`bundle exec exe/terminal_image --help` to check that the CLI works.

## Why does the preview show blocks or escape sequences?

Colored half-blocks are expected with the ANSI renderer. For inline graphics,
see the [renderer selection rules](usage.md#renderer-selection) and check that
the terminal where you view the output supports the selected protocol. Having
`img2sixel` on `PATH` can select Sixel output even if the terminal cannot
display it.

With RubyGems version `1.1.0`, run Ruby with a `PATH` that excludes
`img2sixel` to avoid automatic Sixel selection. TerminalImage then uses ANSI
unless `TERM_PROGRAM` is `iTerm.app`.

To force ANSI output in a truecolor terminal, [install from Git](https://github.com/unhappychoice/terminal_image/blob/master/README.md#install-from-git)
and pass `sixel: false` to the Ruby API. This keyword is unreleased.

## Why does a PNG work when a JPEG, GIF, or WebP fails?

The ANSI renderer reads PNG directly. For JPEG, GIF, and WebP, install
ImageMagick and make sure `magick` or ImageMagick 6's `convert` is on the
`PATH` of the process running TerminalImage. If conversion still fails, see the
[ANSI fallback requirements](https://github.com/unhappychoice/terminal_image/blob/master/README.md#fallback) for policy restrictions and
conversion timeouts, or convert the image to PNG separately and preview that file.

## Why does a URL fail when a local image works?

Use a trusted HTTP or HTTPS URL. In the current source, the downloader follows
redirects but rejects embedded credentials, redirect loops, and redirects from
HTTPS to HTTP. If a redirect fails, try the final trusted image URL directly.
If the server returns `206 Partial Content`, use a URL that serves the full image.

If the download times out, pass `download_timeout:` to the unreleased Ruby
API's `show_url` or `encode_url`. See the [Ruby API reference](usage.md#ruby-api)
for the default and accepted values.

## Why do I get `Incomplete image download`?

In the current source, `received 3 of 20 bytes` means the server declared a
`Content-Length` of 20 bytes but the response ended after 3. Even if the bytes
form a valid image, `show_url` and `encode_url` raise `EOFError` before rendering.
The CLI reports the error on stderr and skips the preview for that input.

Retry the download. If it fails again, check that the server sends the full
response and that its `Content-Length` matches the number of bytes it sends.

## Why does a small image hit the 10 MiB download limit?

In the current source, the CLI and both Ruby URL methods check two cumulative
limits before rendering. The Ruby methods raise `TerminalImage::ImageTooLarge`
with a message that identifies the limit.

- `Image download exceeds the 10485760-byte limit` means the image and any
  redirect bodies read along the way share a 10 MiB budget. Try the final
  trusted image URL directly. If the image alone is too large, use a smaller
  copy or preview a local file.
- `HTTP chunk framing exceeds the 10485760-byte limit` means the chunk-size
  lines (including extensions) and trailer lines in one response exceeded
  10 MiB. This limit is independent of the image size. Try a trusted URL
  that serves the image without chunked transfer encoding.

## Why does a chunked download fail with `response line too long`?

The HTTP parser (`net-http` 0.11.1) limits each chunk-size line (including
extensions) and each trailer line to 1 MiB. A single 2 MiB trailer can cause
`show_url` or `encode_url` to raise `Net::HTTPBadResponse` even when neither
10 MiB limit has been reached. Ask the server operator to shorten
the chunk extensions or trailers, or use a trusted URL that serves the
image without chunked transfer encoding.
