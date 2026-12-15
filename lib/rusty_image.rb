# frozen_string_literal: true

require_relative "rusty_image/version"
require "rusty_image/rusty_image"

module RustyImage
  # Error is defined by the extension, as are two subclasses:
  # LimitError, raised when an image is over the limits given to
  # Image.open, and UnsupportedFormatError, raised by Image.open and
  # Image.dimensions when a file does not start with the signature of
  # JPEG, PNG, GIF or WebP (its name is not looked at), or uses a feature
  # of the format that is not supported, such as a JPEG with arithmetic
  # coding or 12 bits per sample. Other failures to read an image, such as
  # a broken file, raise Error itself.

  # Output formats supported by Image#write.
  FORMATS = %w[jpg jpeg png gif webp].freeze

  # An immutable decoded image. Every operation returns a new Image.
  #
  # Methods implemented in Rust:
  #   Image.open(path, autorot, srgb, max_pixels, max_memory, simd) # decode a file
  #   Image.dimensions(path)          # [width, height] read from the header only
  #   Image.new(width, height, color) # solid image; color is [r, g, b(, a)]
  #   #width, #height, #has_alpha?, #opaque?, #pixel(x, y)
  #   #resize(width, height), #crop(left, top, width, height)
  #   #embed(width, height, left, top, color)
  #   #rotate90, #rotate180, #rotate270, #flip_horizontal, #flip_vertical
  #   #grayscale, #blur(sigma), #sharpen(sigma, threshold)
  class Image
    class << self
      alias_method :_open, :open
      private :_open

      # Decodes the file at +path+. EXIF orientation is applied unless
      # +autorot: false+, and colors are converted from the embedded ICC
      # profile to sRGB unless +srgb: false+.
      #
      # Raises LimitError, before the pixels are decoded, when the image
      # has more than +max_pixels+ pixels or its decoded pixels would take
      # more than +max_memory+ bytes (512 MiB by default). The limits are on
      # the decoded image; operations on it make copies of their own.
      #
      # JPEG is decoded without SIMD by default, as that code is written with
      # +unsafe+ intrinsics. +simd: true+ makes it faster where the CPU
      # supports it; use it only for images that come from a trusted source.
      def open(path, autorot: true, srgb: true, max_pixels: nil, max_memory: nil, simd: false)
        _open(path.to_s, autorot, srgb, max_pixels&.then { Integer(_1) }, max_memory&.then { Integer(_1) },
              simd ? true : false)
      end

      alias_method :_dimensions, :dimensions
      private :_dimensions

      def dimensions(path)
        _dimensions(path.to_s)
      end
    end

    # Saves the image. The format is taken from +format+ or else from the
    # extension of +path+.
    #
    # For JPEG, +quality+ (1-100, 75 by default) sets the quality,
    # +interlace: true+ writes a progressive JPEG (shown at low detail
    # first while it loads) and +optimize_coding: true+ computes Huffman
    # tables for the image, which makes it smaller at the same quality. The
    # names are those of libvips' jpegsave. Transparency is composited over
    # white.
    #
    # For PNG, +compression+ (0-9, as zlib's levels; 9 is the smallest and
    # slowest) sets the compression, a fast level when not given. A PNG
    # whose alpha channel is fully opaque is written without it.
    def write(path, format: nil, **options)
      path = path.to_s
      format ||= File.extname(path).delete_prefix(".")
      _write(path, *save_arguments(format, **options))
      self
    end
    private :_write

    # Encodes the image in +format+ and returns the bytes as a binary
    # String, with the options of #write. For example, to lower the JPEG
    # quality until the result fits in 1 MB:
    #
    #   blob = [85, 80, 75, 70].lazy.map { image.to_blob("jpg", quality: _1) }
    #                          .find { _1.bytesize <= 1_000_000 }
    def to_blob(format, **options)
      _to_blob(*save_arguments(format, **options))
    end
    private :_to_blob

    # Returns the BlurHash (https://blurha.sh) of the image, a short string
    # that clients draw as a blurred placeholder while the image loads.
    # +x_components+ and +y_components+ (1-9) set how much detail it keeps;
    # 4 x 3 is what Mastodon uses.
    def blurhash(x_components: 4, y_components: 3)
      _blurhash(Integer(x_components), Integer(y_components))
    end
    private :_blurhash

    def size
      [width, height]
    end

    def inspect
      "#<#{self.class} #{width}x#{height}#{" alpha" if has_alpha?}>"
    end

    private

    # The arguments of _write and _to_blob after the path.
    def save_arguments(format, quality: nil, compression: nil, interlace: false, optimize_coding: false)
      format = format.to_s.downcase
      raise Error, "unsupported output format: #{format.inspect}" unless FORMATS.include?(format)

      [format, quality&.to_i, compression&.then { Integer(_1) }, interlace ? true : false,
       optimize_coding ? true : false]
    end
  end
end

require_relative "rusty_image/railtie" if defined?(Rails::Railtie)
