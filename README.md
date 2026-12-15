# RustyImage

A lightweight image processing gem that does **not** depend on ImageMagick or libvips.
Image decoding, encoding and processing are implemented in Rust with the [image](https://crates.io/crates/image) crate.

- Works as an adapter for [image_processing](https://github.com/janko/image_processing) (`ImageProcessing::RustyImage`)
- Works as a variant processor for Rails Active Storage

Only common web formats are supported. The format is decided from the first bytes of the file, never from its name. Anything else, and features of these formats that are not supported (such as JPEG with arithmetic coding or 12 bits per sample), raise `RustyImage::UnsupportedFormatError`, so that they can be told from broken files, which raise `RustyImage::Error`:

| Format | Read | Write |
| ------ | ---- | ----- |
| JPEG   | ✓    | ✓ (alpha is flattened onto white; progressive with `interlace: true`) |
| PNG    | ✓    | ✓ (a fully opaque alpha channel is dropped) |
| GIF    | ✓ (first frame) | ✓ (single frame) |
| WebP   | ✓    | ✓ (lossless only; `quality` is ignored) |

Metadata (EXIF, ICC profiles etc.) is never written. EXIF orientation is applied when loading, and colors are converted from the embedded ICC profile to sRGB (with [moxcms](https://crates.io/crates/moxcms)), so that images look the same without their profile.

JPEG is decoded by [zune-jpeg](https://crates.io/crates/zune-jpeg) with its SIMD code turned off: that code is written with `unsafe` intrinsics, and the decoder parses untrusted input. Decoding is slower in exchange. For images from a trusted source, `Image.open(path, simd: true)` (or `loader(simd: true)`) uses SIMD where the CPU supports it.

## Installation

```bash
bundle add rusty_image
```

Building the gem requires a Rust toolchain and libclang (e.g. `apt install libclang-dev`).

## Usage

### ImageProcessing

```ruby
require "image_processing/rusty_image"

thumbnail = ImageProcessing::RustyImage
  .source("photo.jpg")
  .resize_to_limit(800, 800)
  .convert("webp")
  .call # => #<Tempfile ...>
```

Supported operations:

- `resize_to_limit(width, height)`, `resize_to_fit(width, height)` (either dimension can be `nil`)
- `resize_to_fill(width, height, gravity: "centre")`
- `resize_and_pad(width, height, gravity: "centre", background: nil, alpha: nil)`
  (`background` is `[r, g, b(, a)]`, `"#rrggbb"`, `"white"`, `"black"` or `"transparent"`)
- `resize_to_cover(width, height)`
- `rotate(degrees)` (multiples of 90 only), `crop(left, top, width, height)`, `flip(:horizontal | :vertical)`
- `grayscale`, `blur(sigma)`, `sharpen(sigma = 1.0, threshold = 0)`, `strip` (no-op)
- resize operations accept `sharpen: true`
- `saver(quality: 85)` sets JPEG quality (default 75), `saver(interlace: true)` writes progressive JPEG, `saver(optimize_coding: true)` optimizes its Huffman tables (as libvips' jpegsave), `saver(compression: 9)` sets the PNG compression level (0-9, as libvips; a fast level by default); `loader(autorot: false)` disables auto-rotation, `loader(srgb: false)` disables the conversion to sRGB, `loader(max_pixels: 40_000_000, max_memory: 256 * 1024 * 1024)` limits the decoded image

### Active Storage

```ruby
# config/application.rb
config.active_storage.variant_processor = :rusty_image
```

`image_processing` must also be in your Gemfile (Rails apps include it by default).
Variants are generated with `ImageProcessing::RustyImage`, and image width/height are analyzed with RustyImage.

### Low-level API

```ruby
image = RustyImage::Image.open("photo.jpg")
image.resize(200, 100).grayscale.write("out.png")
image.blurhash # => "LEHV6nWB2yk8pyo0adR*.7kCMdnj" (4 x 3 components by default)

# has_alpha? tells whether there is an alpha channel; opaque? whether every
# pixel is fully opaque (an RGBA screenshot usually is)
image.write("out", format: image.opaque? ? "jpg" : "png")

# PNG compression level, 0-9 as zlib (9 is the smallest and slowest)
image.write("out.png", compression: 9)

# Progressive JPEG with optimized Huffman tables (interlace implies optimize_coding)
image.write("out.jpg", quality: 85, interlace: true)

# Encode to a binary String, e.g. to lower the quality until it fits in 1 MB
blob = [85, 80, 75, 70].lazy.map { image.to_blob("jpg", quality: _1) }.find { _1.bytesize <= 1_000_000 }

# Refuse images over the limits before decoding their pixels
RustyImage::Image.open(path, max_pixels: 40_000_000, max_memory: 256 * 1024 * 1024)
# => raises RustyImage::LimitError (a RustyImage::Error) when over
```

Heavy operations release the GVL, so they can run in parallel in multithreaded servers.

## Development

```bash
bin/setup
bundle exec rake # compile and run specs
```

## License

The gem is available as open source under the terms of the [MIT License](https://opensource.org/licenses/MIT).

JPEG is encoded with [jpeg-encoder](https://crates.io/crates/jpeg-encoder), whose license includes the IJG license: this software is based in part on the work of the Independent JPEG Group.
