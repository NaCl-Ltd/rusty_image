# frozen_string_literal: true

require_relative "rusty_image/version"
require "rusty_image/rusty_image"

module RustyImage
  # The exception classes are defined by the extension.

  # @!parse
  #   # Raised when an image cannot be read or written, such as a broken
  #   # file. Its subclasses tell the cases that are not the file's fault.
  #   class Error < StandardError; end
  #
  #   # Raised by Image.open, before the pixels are decoded, when an image
  #   # is over the +max_pixels+ or +max_memory+ limits.
  #   class LimitError < Error; end
  #
  #   # Raised by Image.open and Image.dimensions when a file does not start
  #   # with the signature of JPEG, PNG, GIF or WebP (its name is not looked
  #   # at), or uses a feature of the format that is not supported, such as
  #   # a JPEG with arithmetic coding or 12 bits per sample.
  #   class UnsupportedFormatError < Error; end

  # Output formats supported by Image#write.
  FORMATS = %w[jpg jpeg png gif webp].freeze

  # An immutable decoded image. Every operation returns a new Image.
  #
  # Colors are given as arrays of 0-255 integers: +[l]+ (gray), +[l, a]+,
  # +[r, g, b]+ or +[r, g, b, a]+.
  class Image
    # The methods below are implemented in Rust.

    # @!method self.new(width, height, color)
    #   Creates an image of +width+ x +height+ filled with +color+. It has an
    #   alpha channel only when +color+ is not fully opaque.
    #   @param width [Integer]
    #   @param height [Integer]
    #   @param color [Array<Integer>]
    #   @return [Image]
    #   @raise [ArgumentError] if a dimension is zero or +color+ is malformed

    # @!method width
    #   @return [Integer] the width in pixels

    # @!method height
    #   @return [Integer] the height in pixels

    # @!method has_alpha?
    #   Whether the image has an alpha channel, whatever its values. See
    #   also #opaque?.
    #   @return [Boolean]

    # @!method opaque?
    #   Whether every pixel is fully opaque: true when there is no alpha
    #   channel, or when every alpha value is the maximum. Many opaque
    #   images, such as screenshots saved as PNG, still come with an alpha
    #   channel, which #has_alpha? cannot tell apart from transparency.
    #   @return [Boolean]

    # @!method pixel(x, y)
    #   Returns the pixel at (+x+, +y+), whatever the image's channels.
    #   @param x [Integer]
    #   @param y [Integer]
    #   @return [Array<Integer>] +[r, g, b, a]+, each 0-255
    #   @raise [ArgumentError] if the coordinates are outside of the image

    # @!method resize(width, height)
    #   Resizes to exactly +width+ x +height+, without keeping the aspect
    #   ratio, with a Lanczos3 filter. Large reductions first shrink with a
    #   box filter, for speed.
    #   @param width [Integer]
    #   @param height [Integer]
    #   @return [Image]
    #   @raise [ArgumentError] if a dimension is zero

    # @!method crop(left, top, width, height)
    #   Cuts out the +width+ x +height+ area whose top-left corner is at
    #   (+left+, +top+).
    #   @param left [Integer]
    #   @param top [Integer]
    #   @param width [Integer]
    #   @param height [Integer]
    #   @return [Image]
    #   @raise [ArgumentError] if a dimension is zero or the area is not
    #     inside the image

    # @!method embed(width, height, left, top, color)
    #   Places the image on a +width+ x +height+ canvas filled with +color+,
    #   with its top-left corner at (+left+, +top+), which may be negative.
    #   Parts that fall outside of the canvas are cut off.
    #   @param width [Integer]
    #   @param height [Integer]
    #   @param left [Integer]
    #   @param top [Integer]
    #   @param color [Array<Integer>]
    #   @return [Image]
    #   @raise [ArgumentError] if a dimension is zero or +color+ is malformed

    # @!method rotate90
    #   Rotates 90 degrees clockwise.
    #   @return [Image]

    # @!method rotate180
    #   Rotates 180 degrees.
    #   @return [Image]

    # @!method rotate270
    #   Rotates 270 degrees clockwise (90 degrees counterclockwise).
    #   @return [Image]

    # @!method flip_horizontal
    #   Mirrors left to right.
    #   @return [Image]

    # @!method flip_vertical
    #   Mirrors top to bottom.
    #   @return [Image]

    # @!method grayscale
    #   Converts to grayscale, keeping the alpha channel if any.
    #   @return [Image]

    # @!method blur(sigma)
    #   Blurs with a fast approximation of a Gaussian blur.
    #   @param sigma [Float] the standard deviation, in pixels
    #   @return [Image]
    #   @raise [ArgumentError] if +sigma+ is not positive

    # @!method sharpen(sigma, threshold)
    #   Sharpens with an unsharp mask.
    #   @param sigma [Float] the standard deviation of its blur, in pixels
    #   @param threshold [Integer] the smallest difference from the blurred
    #     image that is sharpened
    #   @return [Image]
    #   @raise [ArgumentError] if +sigma+ is not positive

    # Wrappers that give the Rust methods keyword arguments.
    class << self
      # @!visibility private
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

      # @!visibility private
      alias_method :_dimensions, :dimensions
      private :_dimensions

      # Returns the size of the image at +path+, reading only its header.
      # The EXIF orientation is applied, so this is the size of the image
      # that Image.open returns. Raises UnsupportedFormatError as Image.open
      # does.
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

    # Returns +[width, height]+.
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
