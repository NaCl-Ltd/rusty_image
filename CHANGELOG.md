## [Unreleased]

- Add `Image#blurhash`
- Add `Image#opaque?`, which tells whether every pixel is fully opaque
- Decode JPEG with zune-jpeg directly, with its SIMD code (`unsafe` intrinsics) turned off by default. `simd: true` turns it on
- Add `compression:` (0-9) to `Image#write` and the ImageProcessing saver for PNG
- Write PNG without the alpha channel when it is fully opaque
- Encode JPEG with jpeg-encoder: `interlace:` writes progressive JPEG and `optimize_coding:` optimizes the Huffman tables. A gray image is written as a gray JPEG
- Add `Image#to_blob`, which returns the encoded image as a binary String
- Convert colors from the embedded ICC profile to sRGB when loading (`srgb: false` to disable)
- Add `max_pixels:` and `max_memory:` to `Image.open`, checked before the pixels are decoded. `max_memory` is 512 MiB by default, now for JPEG and WebP as well. Images over the limits raise `RustyImage::LimitError`

## [0.1.0] - 2026-12-03

- Initial release
