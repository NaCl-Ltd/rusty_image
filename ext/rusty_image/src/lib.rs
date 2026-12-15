use std::ffi::c_void;
use std::fs::File;
use std::io::{BufReader, BufWriter};
use std::panic::{catch_unwind, resume_unwind, AssertUnwindSafe};

use image::codecs::gif::GifEncoder;
use image::codecs::png::{CompressionType, FilterType as PngFilter, PngEncoder};
use image::codecs::webp::WebPEncoder;
use image::imageops::FilterType;
use image::metadata::Orientation;
use image::{
    DynamicImage, GenericImageView, ImageDecoder, ImageFormat, ImageReader, Limits, Rgb, RgbImage,
    Rgba, RgbaImage,
};
use magnus::value::Lazy;
use magnus::{function, method, prelude::*, Error, ExceptionClass, RModule, Ruby};

/// `RustyImage::Error`, defined in `init`.
static ERROR_CLASS: Lazy<ExceptionClass> = Lazy::new(|ruby| {
    let module: RModule = ruby.class_object().const_get("RustyImage").unwrap();
    module.const_get("Error").unwrap()
});

fn error(msg: impl std::fmt::Display) -> Error {
    let ruby = Ruby::get().expect("called from a non-Ruby thread");
    Error::new(ruby.get_inner(&ERROR_CLASS), msg.to_string())
}

/// `RustyImage::LimitError`, defined in `init`.
static LIMIT_ERROR_CLASS: Lazy<ExceptionClass> = Lazy::new(|ruby| {
    let module: RModule = ruby.class_object().const_get("RustyImage").unwrap();
    module.const_get("LimitError").unwrap()
});

/// `RustyImage::UnsupportedFormatError`, defined in `init`.
static UNSUPPORTED_FORMAT_ERROR_CLASS: Lazy<ExceptionClass> = Lazy::new(|ruby| {
    let module: RModule = ruby.class_object().const_get("RustyImage").unwrap();
    module.const_get("UnsupportedFormatError").unwrap()
});

/// Why Image.open or Image.dimensions failed, told apart so that an image
/// over the limits raises `RustyImage::LimitError`, and a file that is not
/// in a supported format, or uses a feature of it that the decoders do not
/// support, `RustyImage::UnsupportedFormatError`. A caller can then tell
/// an image it cannot read from a broken one.
enum OpenError {
    Image(image::ImageError),
    Limit(String),
    /// A JPEG that zune-jpeg could not decode.
    Decode(String),
    /// Why the format or its feature is not supported.
    Unsupported(String),
}

impl OpenError {
    /// The Ruby exception, with `doing` (e.g. "load") in its message.
    fn into_ruby(self, doing: &str, path: &str) -> Error {
        let ruby = Ruby::get().expect("called from a non-Ruby thread");
        let (class, detail) = match self {
            OpenError::Limit(msg) => (&LIMIT_ERROR_CLASS, msg),
            OpenError::Image(image::ImageError::Limits(e)) => (&LIMIT_ERROR_CLASS, e.to_string()),
            OpenError::Image(e @ image::ImageError::Unsupported(_)) => {
                (&UNSUPPORTED_FORMAT_ERROR_CLASS, e.to_string())
            }
            OpenError::Image(e) => (&ERROR_CLASS, e.to_string()),
            OpenError::Decode(msg) => (&ERROR_CLASS, msg),
            OpenError::Unsupported(msg) => (&UNSUPPORTED_FORMAT_ERROR_CLASS, msg),
        };
        let message = format!("failed to {doing} {path}: {detail}");
        Error::new(ruby.get_inner(class), message)
    }
}

/// Opens the file at `path` for decoding, with the format decided from its
/// first bytes alone. The extension is not trusted: the supported formats
/// all start with a signature, so a file without one of them is not in a
/// supported format, whatever its name, and is refused before any decoder
/// reads it.
fn open_reader(path: &str) -> Result<ImageReader<BufReader<File>>, OpenError> {
    use std::io::{Read, Seek};

    let mut file = File::open(path)?;
    let mut head = Vec::with_capacity(12);
    (&mut file).take(12).read_to_end(&mut head)?;
    let format = sniff(&head)
        .ok_or_else(|| OpenError::Unsupported("not a JPEG, PNG, GIF or WebP image".into()))?;
    file.rewind()?;
    Ok(ImageReader::with_format(BufReader::new(file), format))
}

/// Why a JPEG that failed to decode is not supported, if that is why: it
/// is coded in a way the decoder does not support (arithmetic coding,
/// lossless or hierarchical), or has other than 8 bits per sample. zune-jpeg
/// reports the precision only in the text of its error, so the frame header
/// is read here instead. None for a JPEG that is merely broken.
fn jpeg_unsupported(bytes: &[u8]) -> Option<String> {
    let mut pos = 2;
    while pos + 4 <= bytes.len() {
        if bytes[pos] != 0xFF {
            return None;
        }
        let marker = bytes[pos + 1];
        match marker {
            // Fill bytes before a marker.
            0xFF => pos += 1,
            // Markers without a segment.
            0x01 | 0xD0..=0xD7 => pos += 2,
            // A start of frame (C4, C8 and CC are other markers): the
            // segment has its length, then the precision.
            0xC0..=0xCF if !matches!(marker, 0xC4 | 0xC8 | 0xCC) => {
                if !matches!(marker, 0xC0..=0xC2) {
                    return Some(format!(
                        "JPEG coded with SOF{} (arithmetic, lossless or hierarchical) is not supported",
                        marker - 0xC0
                    ));
                }
                let precision = *bytes.get(pos + 4)?;
                return (precision != 8)
                    .then(|| format!("JPEG with {precision} bits per sample is not supported"));
            }
            // The end of the image, or the start of the scan, before any
            // frame header.
            0xD9 | 0xDA => return None,
            _ => {
                let length = u16::from_be_bytes([bytes[pos + 2], bytes[pos + 3]]);
                pos += 2 + usize::from(length);
            }
        }
    }
    None
}

/// The format of an image from its first 12 bytes, among those supported.
fn sniff(head: &[u8]) -> Option<ImageFormat> {
    if head.starts_with(&[0xFF, 0xD8, 0xFF]) {
        Some(ImageFormat::Jpeg)
    } else if head.starts_with(b"\x89PNG\r\n\x1a\n") {
        Some(ImageFormat::Png)
    } else if head.starts_with(b"GIF87a") || head.starts_with(b"GIF89a") {
        Some(ImageFormat::Gif)
    } else if head.len() >= 12 && &head[0..4] == b"RIFF" && &head[8..12] == b"WEBP" {
        Some(ImageFormat::WebP)
    } else {
        None
    }
}

impl From<image::ImageError> for OpenError {
    fn from(e: image::ImageError) -> Self {
        OpenError::Image(e)
    }
}

impl From<std::io::Error> for OpenError {
    fn from(e: std::io::Error) -> Self {
        OpenError::Image(e.into())
    }
}

fn arg_error(msg: impl std::fmt::Display) -> Error {
    let ruby = Ruby::get().expect("called from a non-Ruby thread");
    Error::new(ruby.exception_arg_error(), msg.to_string())
}

/// Runs `f` with the GVL released so that other Ruby threads can run while
/// heavy image work is in progress. `f` must not touch any Ruby object.
fn without_gvl<F, R>(f: F) -> R
where
    F: FnOnce() -> R,
{
    struct Data<F, R> {
        func: Option<F>,
        result: Option<std::thread::Result<R>>,
    }

    unsafe extern "C" fn call<F, R>(ptr: *mut c_void) -> *mut c_void
    where
        F: FnOnce() -> R,
    {
        let data = &mut *(ptr as *mut Data<F, R>);
        let func = data.func.take().unwrap();
        data.result = Some(catch_unwind(AssertUnwindSafe(func)));
        std::ptr::null_mut()
    }

    let mut data = Data {
        func: Some(f),
        result: None,
    };
    unsafe {
        rb_sys::rb_thread_call_without_gvl(
            Some(call::<F, R>),
            &mut data as *mut Data<F, R> as *mut c_void,
            None,
            std::ptr::null_mut(),
        );
    }
    match data.result.expect("callback was not called") {
        Ok(r) => r,
        Err(panic) => resume_unwind(panic),
    }
}

fn swaps_dimensions(orientation: Orientation) -> bool {
    matches!(
        orientation,
        Orientation::Rotate90
            | Orientation::Rotate270
            | Orientation::Rotate90FlipH
            | Orientation::Rotate270FlipH
    )
}

/// Converts the pixels from the colors of the ICC profile to sRGB, so that
/// they look the same once the profile is gone (it is never written). A
/// profile that cannot be read or is not an RGB one is ignored: the image is
/// then taken as sRGB, which is what a browser does with an untagged image.
/// CMYK images are already decoded to RGB, and gray ones are left as they
/// are.
fn to_srgb(img: &mut DynamicImage, icc: &[u8]) {
    use moxcms::{ColorProfile, DataColorSpace, Layout, TransformExecutor, TransformOptions};

    fn apply<T: Copy + Default>(
        transform: Result<std::sync::Arc<dyn TransformExecutor<T> + Send + Sync>, moxcms::CmsError>,
        samples: &mut [T],
    ) {
        let Ok(transform) = transform else {
            return;
        };
        let mut out = vec![T::default(); samples.len()];
        if transform.transform(samples, &mut out).is_ok() {
            samples.copy_from_slice(&out);
        }
    }

    let Ok(source) = ColorProfile::new_from_slice(icc) else {
        return;
    };
    if source.color_space != DataColorSpace::Rgb {
        return;
    }
    let srgb = ColorProfile::new_srgb();
    let options = TransformOptions::default();
    let t8 = |layout| source.create_transform_8bit(layout, &srgb, layout, options);
    let t16 = |layout| source.create_transform_16bit(layout, &srgb, layout, options);
    match img {
        DynamicImage::ImageRgb8(buf) => apply(t8(Layout::Rgb), buf),
        DynamicImage::ImageRgba8(buf) => apply(t8(Layout::Rgba), buf),
        DynamicImage::ImageRgb16(buf) => apply(t16(Layout::Rgb), buf),
        DynamicImage::ImageRgba16(buf) => apply(t16(Layout::Rgba), buf),
        DynamicImage::ImageRgb32F(_) | DynamicImage::ImageRgba32F(_) => {
            let mut rgba = img.to_rgba16();
            apply(t16(Layout::Rgba), &mut rgba);
            *img = DynamicImage::ImageRgba16(rgba);
        }
        _ => {}
    }
}

/// Decodes a JPEG with zune-jpeg directly rather than through image, so that
/// its SIMD code can be turned off: the IDCT, upsampling and color
/// conversion for AVX2 and NEON are written with `unsafe` intrinsics, which
/// would put the parsing of untrusted input outside of what the compiler
/// checks. image enables them and gives no way to turn them off, and since
/// it depends on zune-jpeg with its default features, they are compiled in
/// anyway; `set_use_unsafe(false)` keeps them from being run. Decoding is
/// slower, which matters less than safety for uploaded images. When `simd`
/// is true, for input that is trusted, the SIMD code is used where the CPU
/// supports it.
///
/// The output is 8-bit RGB, RGBA, gray or gray with alpha as in the input;
/// CMYK and YCCK are converted to RGB, as image does. `check` is called with
/// the dimensions and the size of the decoded buffer before decoding.
fn decode_jpeg(
    bytes: &[u8],
    srgb: bool,
    simd: bool,
    check: impl Fn(u32, u32, u64) -> Result<(), OpenError>,
) -> Result<(DynamicImage, Orientation, Option<Vec<u8>>), OpenError> {
    use image::{GrayAlphaImage, GrayImage};
    use zune_core::bytestream::ZCursor;
    use zune_core::colorspace::ColorSpace;
    use zune_core::options::DecoderOptions;
    use zune_jpeg::errors::DecodeErrors;

    let decode_error = |e: DecodeErrors| match e {
        DecodeErrors::LargeDimensions(_) => OpenError::Limit(e.to_string()),
        DecodeErrors::Unsupported(_) => OpenError::Unsupported(e.to_string()),
        e => match jpeg_unsupported(bytes) {
            Some(msg) => OpenError::Unsupported(msg),
            None => OpenError::Decode(e.to_string()),
        },
    };
    // No limit on the dimensions here: check applies the caller's limits.
    let options = DecoderOptions::default()
        .set_use_unsafe(simd)
        .set_strict_mode(false)
        .set_max_width(usize::MAX)
        .set_max_height(usize::MAX);
    let mut decoder = zune_jpeg::JpegDecoder::new_with_options(ZCursor::new(bytes), options);
    decoder.decode_headers().map_err(decode_error)?;
    let (width, height) = decoder.dimensions().expect("headers were decoded");
    // A JPEG is at most 65535 x 65535.
    let (width, height) = (width as u32, height as u32);
    let color_space = match decoder.input_colorspace().expect("headers were decoded") {
        cs @ (ColorSpace::RGB | ColorSpace::RGBA | ColorSpace::Luma | ColorSpace::LumaA) => cs,
        _ => ColorSpace::RGB,
    };
    decoder.set_options(decoder.options().jpeg_set_out_colorspace(color_space));
    let channels = color_space.num_components() as u64;
    let bytes = u64::from(width) * u64::from(height) * channels;
    check(width, height, bytes)?;

    let orientation = decoder
        .exif()
        .and_then(|exif| Orientation::from_exif_chunk(exif))
        .unwrap_or(Orientation::NoTransforms);
    let icc_profile = if srgb { decoder.icc_profile() } else { None };
    let data = decoder.decode().map_err(decode_error)?;
    let short = || OpenError::Decode("the decoded data is shorter than the image".into());
    let img = match color_space {
        ColorSpace::RGB => {
            DynamicImage::ImageRgb8(RgbImage::from_raw(width, height, data).ok_or_else(short)?)
        }
        ColorSpace::RGBA => {
            DynamicImage::ImageRgba8(RgbaImage::from_raw(width, height, data).ok_or_else(short)?)
        }
        ColorSpace::Luma => {
            DynamicImage::ImageLuma8(GrayImage::from_raw(width, height, data).ok_or_else(short)?)
        }
        _ => DynamicImage::ImageLumaA8(
            GrayAlphaImage::from_raw(width, height, data).ok_or_else(short)?,
        ),
    };
    Ok((img, orientation, icc_profile))
}

fn parse_color(color: &[u8]) -> Result<Rgba<u8>, Error> {
    match *color {
        [l] => Ok(Rgba([l, l, l, 255])),
        [l, a] => Ok(Rgba([l, l, l, a])),
        [r, g, b] => Ok(Rgba([r, g, b, 255])),
        [r, g, b, a] => Ok(Rgba([r, g, b, a])),
        _ => Err(arg_error("color must have 1 to 4 components")),
    }
}

#[derive(magnus::TypedData)]
#[magnus(class = "RustyImage::Image", free_immediately, size)]
struct Image {
    inner: DynamicImage,
}

impl Image {
    fn wrap(inner: DynamicImage) -> Self {
        Image { inner }
    }

    /// Image.open(path, autorot, srgb, max_pixels, max_memory, simd) --
    /// decodes the file. The format is detected from the content. When
    /// `autorot` is true, EXIF orientation is applied. When `srgb` is true,
    /// the colors are converted from the embedded ICC profile, if any, to
    /// sRGB. When `simd` is true, JPEG is decoded with SIMD (see
    /// decode_jpeg).
    ///
    /// The image is refused before its pixels are decoded when it has more
    /// than `max_pixels` pixels or its decoded buffer would take more than
    /// `max_memory` bytes (512 MiB when nil), so that a small file that
    /// expands to a huge image cannot exhaust the memory.
    fn open(
        path: String,
        autorot: bool,
        srgb: bool,
        max_pixels: Option<u64>,
        max_memory: Option<u64>,
        simd: bool,
    ) -> Result<Self, Error> {
        let result = without_gvl(|| -> Result<DynamicImage, OpenError> {
            let mut reader = open_reader(&path)?;
            let mut limits = Limits::default();
            if let Some(max) = max_memory {
                limits.max_alloc = Some(max);
            }
            let max_alloc = limits.max_alloc;
            // Called with the size of the decoded buffer before the pixels
            // are decoded. PNG and GIF check max_alloc themselves, but the
            // JPEG and WebP decoders do not, so the buffer is checked here.
            let check = |width: u32, height: u32, bytes: u64| -> Result<(), OpenError> {
                let pixels = u64::from(width) * u64::from(height);
                if let Some(max) = max_pixels.filter(|&max| pixels > max) {
                    return Err(OpenError::Limit(format!(
                        "{width}x{height} is more than {max} pixels"
                    )));
                }
                if let Some(max) = max_alloc.filter(|&max| bytes > max) {
                    return Err(OpenError::Limit(format!(
                        "{width}x{height} needs {bytes} bytes, more than {max}"
                    )));
                }
                Ok(())
            };
            let (mut img, orientation, icc_profile) = if reader.format() == Some(ImageFormat::Jpeg)
            {
                drop(reader);
                decode_jpeg(&std::fs::read(&path)?, srgb, simd, check)?
            } else {
                reader.limits(limits);
                let mut decoder = reader.into_decoder()?;
                let (width, height) = decoder.dimensions();
                check(width, height, decoder.total_bytes())?;
                let orientation = decoder.orientation()?;
                let icc_profile = if srgb { decoder.icc_profile()? } else { None };
                let img = DynamicImage::from_decoder(decoder)?;
                (img, orientation, icc_profile)
            };
            if let Some(icc) = icc_profile {
                to_srgb(&mut img, &icc);
            }
            if autorot {
                img.apply_orientation(orientation);
            }
            Ok(img)
        });
        result
            .map(Image::wrap)
            .map_err(|e| e.into_ruby("load", &path))
    }

    /// Image.dimensions(path) -- reads only the header and returns
    /// [width, height] (after applying EXIF orientation).
    fn dimensions(path: String) -> Result<(u32, u32), Error> {
        let result = without_gvl(|| -> Result<(u32, u32), OpenError> {
            let reader = open_reader(&path)?;
            let jpeg = reader.format() == Some(ImageFormat::Jpeg);
            let mut decoder = match reader.into_decoder() {
                Ok(decoder) => decoder,
                // As in decode_jpeg, a JPEG the decoder cannot read may be
                // one it does not support rather than a broken one.
                Err(e) if jpeg => {
                    return Err(match jpeg_unsupported(&std::fs::read(&path)?) {
                        Some(msg) => OpenError::Unsupported(msg),
                        None => e.into(),
                    })
                }
                Err(e) => return Err(e.into()),
            };
            let (w, h) = decoder.dimensions();
            let orientation = decoder.orientation()?;
            Ok(if swaps_dimensions(orientation) {
                (h, w)
            } else {
                (w, h)
            })
        });
        result.map_err(|e| e.into_ruby("read", &path))
    }

    /// Image.new(width, height, color) -- creates a solid image.
    fn new(width: u32, height: u32, color: Vec<u8>) -> Result<Self, Error> {
        if width == 0 || height == 0 {
            return Err(arg_error("width and height must be positive"));
        }
        let c = parse_color(&color)?;
        let img = if c[3] == 255 {
            DynamicImage::ImageRgb8(RgbImage::from_pixel(width, height, Rgb([c[0], c[1], c[2]])))
        } else {
            DynamicImage::ImageRgba8(RgbaImage::from_pixel(width, height, c))
        };
        Ok(Image::wrap(img))
    }

    fn width(&self) -> u32 {
        self.inner.width()
    }

    fn height(&self) -> u32 {
        self.inner.height()
    }

    /// Whether the pixel type has an alpha channel, whatever its values.
    fn has_alpha(&self) -> bool {
        self.inner.color().has_alpha()
    }

    /// Whether every pixel is fully opaque: true when there is no alpha
    /// channel, or when every alpha value is the maximum. Many opaque
    /// images, such as screenshots saved as PNG, still come with an alpha
    /// channel, which `has_alpha?` cannot tell apart from transparency.
    fn is_opaque(&self) -> bool {
        let img = &self.inner;
        without_gvl(|| is_opaque(img))
    }

    /// Returns the pixel at (x, y) as [r, g, b, a].
    fn pixel(&self, x: u32, y: u32) -> Result<Vec<u8>, Error> {
        if x >= self.inner.width() || y >= self.inner.height() {
            return Err(arg_error("coordinates out of bounds"));
        }
        Ok(self.inner.get_pixel(x, y).0.to_vec())
    }

    /// Resizes to exactly width x height. Large reductions are done in two
    /// steps (fast box-filter shrink, then Lanczos3) for speed.
    fn resize(&self, width: u32, height: u32) -> Result<Self, Error> {
        if width == 0 || height == 0 {
            return Err(arg_error("width and height must be positive"));
        }
        let img = &self.inner;
        let out = without_gvl(|| {
            if img.width() >= width * 4 && img.height() >= height * 4 {
                img.thumbnail_exact(width * 2, height * 2)
                    .resize_exact(width, height, FilterType::Lanczos3)
            } else {
                img.resize_exact(width, height, FilterType::Lanczos3)
            }
        });
        Ok(Image::wrap(out))
    }

    fn crop(&self, left: u32, top: u32, width: u32, height: u32) -> Result<Self, Error> {
        if width == 0 || height == 0 {
            return Err(arg_error("width and height must be positive"));
        }
        if left.checked_add(width).is_none_or(|r| r > self.inner.width())
            || top.checked_add(height).is_none_or(|b| b > self.inner.height())
        {
            return Err(arg_error("crop area is outside of the image"));
        }
        Ok(Image::wrap(self.inner.crop_imm(left, top, width, height)))
    }

    /// Places the image on a canvas of width x height filled with `color`,
    /// with its top-left corner at (left, top).
    fn embed(&self, width: u32, height: u32, left: i64, top: i64, color: Vec<u8>) -> Result<Self, Error> {
        if width == 0 || height == 0 {
            return Err(arg_error("width and height must be positive"));
        }
        let c = parse_color(&color)?;
        let img = &self.inner;
        let out = without_gvl(|| {
            if c[3] == 255 && !img.color().has_alpha() {
                let mut canvas = RgbImage::from_pixel(width, height, Rgb([c[0], c[1], c[2]]));
                image::imageops::replace(&mut canvas, &img.to_rgb8(), left, top);
                DynamicImage::ImageRgb8(canvas)
            } else {
                let mut canvas = RgbaImage::from_pixel(width, height, c);
                image::imageops::replace(&mut canvas, &img.to_rgba8(), left, top);
                DynamicImage::ImageRgba8(canvas)
            }
        });
        Ok(Image::wrap(out))
    }

    fn rotate90(&self) -> Self {
        Image::wrap(self.inner.rotate90())
    }

    fn rotate180(&self) -> Self {
        Image::wrap(self.inner.rotate180())
    }

    fn rotate270(&self) -> Self {
        Image::wrap(self.inner.rotate270())
    }

    fn flip_horizontal(&self) -> Self {
        Image::wrap(self.inner.fliph())
    }

    fn flip_vertical(&self) -> Self {
        Image::wrap(self.inner.flipv())
    }

    fn grayscale(&self) -> Self {
        Image::wrap(self.inner.grayscale())
    }

    fn blur(&self, sigma: f32) -> Result<Self, Error> {
        if sigma <= 0.0 {
            return Err(arg_error("sigma must be positive"));
        }
        let img = &self.inner;
        Ok(Image::wrap(without_gvl(|| img.fast_blur(sigma))))
    }

    fn sharpen(&self, sigma: f32, threshold: i32) -> Result<Self, Error> {
        if sigma <= 0.0 {
            return Err(arg_error("sigma must be positive"));
        }
        let img = &self.inner;
        Ok(Image::wrap(without_gvl(|| img.unsharpen(sigma, threshold))))
    }

    /// Returns the BlurHash of the image with `x` by `y` components (1-9
    /// each). It is computed on a copy no larger than 64 px on its longer
    /// side: a few components need no detail, and the cost of encoding grows
    /// with the number of pixels.
    fn blurhash(&self, x: u32, y: u32) -> Result<String, Error> {
        if !(1..=9).contains(&x) || !(1..=9).contains(&y) {
            return Err(arg_error("components must be between 1 and 9"));
        }
        let img = &self.inner;
        let result = without_gvl(|| {
            let (width, height) = img.dimensions();
            let scale = f64::min(1.0, 64.0 / f64::from(width.max(height)));
            let w = ((f64::from(width) * scale).round() as u32).max(1);
            let h = ((f64::from(height) * scale).round() as u32).max(1);
            let small = if (w, h) == (width, height) {
                img.to_rgba8()
            } else {
                img.resize_exact(w, h, FilterType::Triangle).to_rgba8()
            };
            blurhash::encode(x, y, w, h, small.as_raw())
        });
        result.map_err(|e| error(format!("failed to compute blurhash: {e:?}")))
    }

    /// Writes the image to `path` in `format`, with the options described at
    /// `SaveOptions::new`.
    fn write(
        &self,
        path: String,
        format: String,
        quality: Option<u8>,
        compression: Option<u8>,
        interlace: bool,
        optimize_coding: bool,
    ) -> Result<(), Error> {
        let options = SaveOptions::new(format, quality, compression, interlace, optimize_coding)?;
        let img = &self.inner;
        let result = without_gvl(|| -> image::ImageResult<()> {
            let mut w = BufWriter::new(File::create(&path)?);
            encode(img, &options, &mut w)?;
            use std::io::Write;
            w.flush()?;
            Ok(())
        });
        result.map_err(|e| error(format!("failed to save {path}: {e}")))
    }

    /// Encodes the image in `format` and returns the bytes as a binary
    /// String, with the same options as `write`. Lets the caller check the
    /// size of the result, for example to lower the quality until it fits,
    /// without writing files.
    fn to_blob(
        &self,
        format: String,
        quality: Option<u8>,
        compression: Option<u8>,
        interlace: bool,
        optimize_coding: bool,
    ) -> Result<magnus::RString, Error> {
        let options = SaveOptions::new(format, quality, compression, interlace, optimize_coding)?;
        let img = &self.inner;
        let result = without_gvl(|| -> image::ImageResult<Vec<u8>> {
            let mut bytes = Vec::new();
            encode(img, &options, &mut bytes)?;
            Ok(bytes)
        });
        let bytes = result.map_err(|e| error(format!("failed to encode: {e}")))?;
        let ruby = Ruby::get().expect("called from a non-Ruby thread");
        Ok(ruby.str_from_slice(&bytes))
    }
}

/// How `write` and `to_blob` encode the image.
struct SaveOptions {
    format: String,
    quality: u8,
    compression: CompressionType,
    interlace: bool,
    optimize_coding: bool,
}

impl SaveOptions {
    /// `format` is "jpg", "jpeg", "png", "gif" or "webp".
    ///
    /// For JPEG, `quality` (1-100, 75 when nil) sets the quality,
    /// `interlace` writes a progressive JPEG, which browsers show at low
    /// detail first, and `optimize_coding` computes Huffman tables for the
    /// image, which makes it smaller at the same quality. The names are
    /// those of libvips' jpegsave. `interlace` implies `optimize_coding`,
    /// as in libjpeg: with the standard tables a progressive JPEG came out
    /// twice the size of a baseline one.
    ///
    /// For PNG, `compression` (0-9, as zlib's levels: 0 stores the data
    /// uncompressed, 9 is the smallest and slowest; image's fast level when
    /// nil) sets the compression. An image whose alpha channel is fully
    /// opaque is written without it, which is smaller and shows the same
    /// pixels.
    fn new(
        format: String,
        quality: Option<u8>,
        compression: Option<u8>,
        interlace: bool,
        optimize_coding: bool,
    ) -> Result<Self, Error> {
        let format = format.to_ascii_lowercase();
        if !matches!(format.as_str(), "jpg" | "jpeg" | "png" | "gif" | "webp") {
            return Err(error(format!("unsupported output format: {format}")));
        }
        let compression = match compression {
            None => CompressionType::Fast,
            Some(level @ 0..=9) => CompressionType::Level(level),
            Some(_) => return Err(arg_error("compression must be between 0 and 9")),
        };
        Ok(SaveOptions {
            format,
            quality: quality.unwrap_or(75).clamp(1, 100),
            compression,
            interlace,
            optimize_coding,
        })
    }
}

fn encode<W: std::io::Write>(
    img: &DynamicImage,
    options: &SaveOptions,
    w: &mut W,
) -> image::ImageResult<()> {
    match options.format.as_str() {
        "jpg" | "jpeg" => encode_jpeg(img, options, w)?,
        "png" => {
            let encoder = PngEncoder::new_with_quality(w, options.compression, PngFilter::Adaptive);
            // PNG has no floating point samples.
            let wide = match img {
                DynamicImage::ImageRgb32F(_) | DynamicImage::ImageRgba32F(_) => {
                    Some(DynamicImage::ImageRgba16(img.to_rgba16()))
                }
                _ => None,
            };
            let img = wide.as_ref().unwrap_or(img);
            match without_opaque_alpha(img) {
                Some(opaque) => opaque.write_with_encoder(encoder)?,
                None => img.write_with_encoder(encoder)?,
            }
        }
        "gif" => {
            let mut encoder = GifEncoder::new(w);
            encoder.encode_frame(image::Frame::new(img.to_rgba8()))?;
        }
        "webp" => {
            let converted = if img.color().has_alpha() {
                DynamicImage::ImageRgba8(img.to_rgba8())
            } else {
                DynamicImage::ImageRgb8(img.to_rgb8())
            };
            converted.write_with_encoder(WebPEncoder::new_lossless(w))?
        }
        _ => unreachable!("checked by SaveOptions::new"),
    }
    Ok(())
}

/// Encodes a JPEG with jpeg-encoder, which unlike image's encoder can write
/// progressive JPEG and optimize the Huffman tables. It is built without its
/// SIMD feature, so it has no `unsafe` code. Transparency is composited over
/// white, and a gray image is written as a gray JPEG.
fn encode_jpeg<W: std::io::Write>(
    img: &DynamicImage,
    options: &SaveOptions,
    w: &mut W,
) -> image::ImageResult<()> {
    use jpeg_encoder::{ColorType, Encoder};

    let encoding_error = |e: Box<dyn std::error::Error + Send + Sync>| {
        image::ImageError::Encoding(image::error::EncodingError::new(
            ImageFormat::Jpeg.into(),
            e,
        ))
    };
    let (width, height) = img.dimensions();
    let (Ok(w16), Ok(h16)) = (u16::try_from(width), u16::try_from(height)) else {
        return Err(encoding_error(
            format!("{width}x{height} is larger than JPEG allows (65535x65535)").into(),
        ));
    };
    let gray = matches!(
        img,
        DynamicImage::ImageLuma8(_)
            | DynamicImage::ImageLumaA8(_)
            | DynamicImage::ImageLuma16(_)
            | DynamicImage::ImageLumaA16(_)
    );
    let flat = flatten(img);
    let (data, color_type) = if gray {
        (flat.to_luma8().into_raw(), ColorType::Luma)
    } else {
        (flat.into_rgb8().into_raw(), ColorType::Rgb)
    };
    let mut encoder = Encoder::new(w, options.quality);
    encoder.set_progressive(options.interlace);
    encoder.set_optimized_huffman_tables(options.optimize_coding || options.interlace);
    encoder
        .encode(&data, w16, h16, color_type)
        .map_err(|e| encoding_error(e.into()))
}

/// Whether every pixel is fully opaque (see `Image#opaque?`).
fn is_opaque(img: &DynamicImage) -> bool {
    fn all_max<T: Copy + PartialEq>(samples: &[T], channels: usize, max: T) -> bool {
        samples
            .chunks_exact(channels)
            .all(|pixel| pixel[channels - 1] == max)
    }

    match img {
        DynamicImage::ImageLumaA8(buf) => all_max(buf, 2, u8::MAX),
        DynamicImage::ImageRgba8(buf) => all_max(buf, 4, u8::MAX),
        DynamicImage::ImageLumaA16(buf) => all_max(buf, 2, u16::MAX),
        DynamicImage::ImageRgba16(buf) => all_max(buf, 4, u16::MAX),
        DynamicImage::ImageRgba32F(buf) => buf.pixels().all(|p| p.0[3] >= 1.0),
        _ => !img.color().has_alpha(),
    }
}

/// The image without its alpha channel, at the same bit depth, when the
/// channel is there but fully opaque; None otherwise.
fn without_opaque_alpha(img: &DynamicImage) -> Option<DynamicImage> {
    if !img.color().has_alpha() || !is_opaque(img) {
        return None;
    }
    match img {
        DynamicImage::ImageLumaA8(_) => Some(DynamicImage::ImageLuma8(img.to_luma8())),
        DynamicImage::ImageRgba8(_) => Some(DynamicImage::ImageRgb8(img.to_rgb8())),
        DynamicImage::ImageLumaA16(_) => Some(DynamicImage::ImageLuma16(img.to_luma16())),
        DynamicImage::ImageRgba16(_) => Some(DynamicImage::ImageRgb16(img.to_rgb16())),
        _ => None,
    }
}

/// Converts to 8-bit RGB, compositing any transparency over white.
fn flatten(img: &DynamicImage) -> DynamicImage {
    if !img.color().has_alpha() {
        return DynamicImage::ImageRgb8(img.to_rgb8());
    }
    let rgba = img.to_rgba8();
    let rgb = RgbImage::from_fn(rgba.width(), rgba.height(), |x, y| {
        let Rgba([r, g, b, a]) = *rgba.get_pixel(x, y);
        let blend = |c: u8| ((c as u32 * a as u32 + 255 * (255 - a as u32) + 127) / 255) as u8;
        Rgb([blend(r), blend(g), blend(b)])
    });
    DynamicImage::ImageRgb8(rgb)
}

impl magnus::DataTypeFunctions for Image {
    fn size(&self) -> usize {
        std::mem::size_of::<Self>() + self.inner.as_bytes().len()
    }
}

#[magnus::init]
fn init(ruby: &Ruby) -> Result<(), Error> {
    let module = ruby.define_module("RustyImage")?;
    let error = module.define_error("Error", ruby.exception_standard_error())?;
    module.define_error("LimitError", error)?;
    module.define_error("UnsupportedFormatError", error)?;

    let class = module.define_class("Image", ruby.class_object())?;
    class.define_singleton_method("open", function!(Image::open, 6))?;
    class.define_singleton_method("dimensions", function!(Image::dimensions, 1))?;
    class.define_singleton_method("new", function!(Image::new, 3))?;
    class.define_method("width", method!(Image::width, 0))?;
    class.define_method("height", method!(Image::height, 0))?;
    class.define_method("has_alpha?", method!(Image::has_alpha, 0))?;
    class.define_method("opaque?", method!(Image::is_opaque, 0))?;
    class.define_method("pixel", method!(Image::pixel, 2))?;
    class.define_method("resize", method!(Image::resize, 2))?;
    class.define_method("crop", method!(Image::crop, 4))?;
    class.define_method("embed", method!(Image::embed, 5))?;
    class.define_method("rotate90", method!(Image::rotate90, 0))?;
    class.define_method("rotate180", method!(Image::rotate180, 0))?;
    class.define_method("rotate270", method!(Image::rotate270, 0))?;
    class.define_method("flip_horizontal", method!(Image::flip_horizontal, 0))?;
    class.define_method("flip_vertical", method!(Image::flip_vertical, 0))?;
    class.define_method("grayscale", method!(Image::grayscale, 0))?;
    class.define_method("blur", method!(Image::blur, 1))?;
    class.define_method("sharpen", method!(Image::sharpen, 2))?;
    class.define_method("_blurhash", method!(Image::blurhash, 2))?;
    class.define_method("_write", method!(Image::write, 6))?;
    class.define_method("_to_blob", method!(Image::to_blob, 5))?;
    Ok(())
}
