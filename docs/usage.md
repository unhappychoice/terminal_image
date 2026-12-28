# Usage reference

This reference describes the current source. For the unreleased CLI, follow the
[checkout instructions](https://github.com/unhappychoice/terminal_image/blob/master/README.md#command-line).

## Command line

```text
bundle exec exe/terminal_image [options] PATH_OR_URL [PATH_OR_URL ...]
```

Pass one or more local file paths or trusted HTTP(S) URLs. Use `-h` or `--help` to print
usage. If a local path starts with a hyphen, place `--` before it to end option
parsing. The command selects the renderer automatically and writes previews to
stdout. Pass `--size COLSxROWS` to fit each preview within the specified dimensions.

```sh
bundle exec exe/terminal_image --size 40x12 screenshots/*.png
bundle exec exe/terminal_image --size 40x12 screenshot.png https://example.com/reference.png
```

With multiple inputs, the command processes them in argument order and prints a
source label for each input, with a blank line between entries. URL labels omit
credentials, query strings, and fragments. With one input, the preview has no
label. The command reports failed inputs on stderr, continues with the rest of
the batch, and exits with status 1 if any input failed.

## Ruby API

| Method | Input | Output |
| --- | --- | --- |
| `TerminalImage.show(file, sixel: nil, size: nil)` | Open local file | Prints the preview to stdout |
| `TerminalImage.show_url(url, sixel: nil, size: nil, download_timeout: 30)` | HTTP(S) URL | Downloads the image and prints the preview to stdout |
| `TerminalImage.encode(file, sixel: nil, size: nil)` | Open local file | Returns the encoded preview as a string |
| `TerminalImage.encode_url(url, sixel: nil, size: nil, download_timeout: 30)` | HTTP(S) URL | Downloads the image and returns the encoded preview as a string |

Open local images in binary mode (`'rb'`). When using either URL method, pass
a trusted URL without embedded credentials.

Both URL methods and the CLI reject responses with a `Content-Length` over
10 MiB, even when TerminalImage would skip the redirect body to open a new
connection.

Two cumulative limits also apply:

- The image body and any redirect bodies read along the way share a 10 MiB limit.
- Each chunked HTTP response has its own 10 MiB limit for chunk-size lines
  (including extensions) and trailer lines combined.

If any limit is exceeded, the Ruby methods raise `TerminalImage::ImageTooLarge`
before rendering and the CLI reports the error on stderr. If a small image
fails because of redirect bodies, try the final trusted image URL directly.

The HTTP parser (`net-http` 0.11.1) also limits each chunk-size line (including
extensions) and each trailer line to 1 MiB. If a line exceeds this limit before
the response reaches the 10 MiB framing limit, both Ruby methods raise
`Net::HTTPBadResponse` with the message `response line too long` before rendering.

The entire download, including redirects, has a 30-second deadline by default.
Pass a finite positive number of seconds up to 2,147,483,647 as `download_timeout:` to change it.
Fractional seconds are supported. Values outside this range raise `ArgumentError` before a connection is opened.
An expired deadline raises `Timeout::Error` before rendering.

Pass `size: [columns, rows]` to any Ruby method to fit the preview within the
specified dimensions. Both values must be positive integers.

## Proxy settings

In the current source, URL downloads use Ruby's proxy settings. Set
`http_proxy` for HTTP image URLs and `https_proxy` (or `HTTPS_PROXY`) for HTTPS
image URLs. Both settings take an HTTP proxy URL such as
`http://proxy.example.com:8080`. Set `no_proxy` (or `NO_PROXY`) to a
comma-separated list of hosts that should connect directly.

These settings apply to the CLI and both Ruby URL methods. The downloader
checks the proxy settings again for each redirect target.

## Renderer selection

With `sixel: nil` (the default), TerminalImage selects the initial backend in this order:

1. Kitty for PNG files when `TERM` is `xterm-kitty` and `TMUX` and `STY` are both empty or unset.
2. iTerm2 when `TERM_PROGRAM` is `iTerm.app`.
3. Sixel when `img2sixel` is executable on `PATH`.
4. ANSI otherwise.

Pass `sixel: false` to use ANSI, or `sixel: true` to select Sixel initially when
`img2sixel` is available and ANSI otherwise.

With `size:` or `--size`, Kitty, iTerm2, and Sixel use the console's total
pixel dimensions and its column and row counts to calculate the preview's
pixel limits. The current source reads those values on Linux, macOS, and BSD.
When it cannot calculate positive limits, such as when the console reports
zero pixel dimensions or the process has no controlling terminal, it uses
ANSI. This also applies to `sixel: true` with `img2sixel` installed. Omit the
size option to use the normal renderer selection without this check.

For ANSI output, TerminalImage uses the console
width if positive, then a positive `COLUMNS` value, then 80 columns. With a
size limit, it uses the smaller of that width and the requested number of
columns, with up to two image pixel rows per requested terminal row. It looks
for ImageMagick on `PATH` to convert JPEG, GIF, and WebP images. See the
[ANSI fallback format requirements](https://github.com/unhappychoice/terminal_image/blob/master/README.md#fallback) for conversion restrictions.

### Converter lookup

For each command (`img2sixel`, `magick`, or `convert`), TerminalImage searches
`PATH` directories in order. An empty entry means the current working directory,
even when the entire value is empty. If `PATH` is unset, TerminalImage finds
no converters.

On Windows, TerminalImage tries the extensions in `PATHEXT` in order within
each directory. For example, with `PATHEXT=.BAT;.EXE`, it checks
`img2sixel.BAT` before `img2sixel.EXE`. On POSIX systems, it ignores
`PATHEXT` and looks for the command name without an extension.
