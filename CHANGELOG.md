## [Unreleased]

- Add `Image#blurhash`
- Add `Image#opaque?`, which tells whether every pixel is fully opaque
- Convert colors from the embedded ICC profile to sRGB when loading (`srgb: false` to disable)
- Add `max_pixels:` and `max_memory:` to `Image.open`, checked before the pixels are decoded. `max_memory` is 512 MiB by default, now for JPEG and WebP as well. Images over the limits raise `RustyImage::LimitError`

## [0.1.0] - 2026-12-03

- Initial release
