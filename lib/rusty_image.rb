# frozen_string_literal: true

require_relative "rusty_image/version"
require "rusty_image/rusty_image"

module RustyImage
  # Output formats supported by Image#write.
  FORMATS = %w[jpg jpeg png gif webp].freeze

  # An immutable decoded image. Every operation returns a new Image.
  #
  # Methods implemented in Rust:
  #   Image.open(path, autorot)       # decode a file (format detected from content)
  #   Image.dimensions(path)          # [width, height] read from the header only
  #   Image.new(width, height, color) # solid image; color is [r, g, b(, a)]
  #   #width, #height, #has_alpha?, #pixel(x, y)
  #   #resize(width, height), #crop(left, top, width, height)
  #   #embed(width, height, left, top, color)
  #   #rotate90, #rotate180, #rotate270, #flip_horizontal, #flip_vertical
  #   #grayscale, #blur(sigma), #sharpen(sigma, threshold)
  class Image
    class << self
      alias_method :_open, :open
      private :_open

      def open(path, autorot: true)
        _open(path.to_s, autorot)
      end

      alias_method :_dimensions, :dimensions
      private :_dimensions

      def dimensions(path)
        _dimensions(path.to_s)
      end
    end

    # Saves the image. The format is taken from +format+ or else from the
    # extension of +path+. +quality+ (1-100) applies to JPEG only.
    def write(path, format: nil, quality: nil)
      path = path.to_s
      format ||= File.extname(path).delete_prefix(".")
      format = format.to_s.downcase
      raise Error, "unsupported output format: #{format.inspect}" unless FORMATS.include?(format)

      _write(path, format, quality&.to_i)
      self
    end
    private :_write

    def size
      [width, height]
    end

    def inspect
      "#<#{self.class} #{width}x#{height}#{" alpha" if has_alpha?}>"
    end
  end
end

require_relative "rusty_image/railtie" if defined?(Rails::Railtie)
