# frozen_string_literal: true

require "image_processing"
require "rusty_image"

module ImageProcessing
  # ImageProcessing adapter backed by RustyImage.
  #
  #   ImageProcessing::RustyImage
  #     .source(file)
  #     .resize_to_limit(400, 400)
  #     .convert("webp")
  #     .call
  module RustyImage
    extend Chainable

    # Returns whether the given image file can be decoded.
    def self.valid_image?(file)
      path = file.respond_to?(:path) ? file.path : file.to_s
      ::RustyImage::Image.open(path)
      true
    rescue ::RustyImage::Error
      false
    end

    class Processor < ImageProcessing::Processor
      accumulator :image, ::RustyImage::Image

      # Loads the image. Images are auto-rotated according to EXIF orientation
      # unless +autorot: false+ is given, and converted from their ICC profile
      # to sRGB unless +srgb: false+ is given. +max_pixels+, +max_memory+ and
      # +simd+ are passed to RustyImage::Image.open. Other loader options
      # (e.g. +page+, passed by Active Storage) are ignored.
      def self.load_image(path_or_image, autorot: true, srgb: true, max_pixels: nil, max_memory: nil, simd: false,
                          **_options)
        return path_or_image if path_or_image.is_a?(::RustyImage::Image)

        ::RustyImage::Image.open(path_or_image, autorot: autorot, srgb: srgb,
                                                max_pixels: max_pixels, max_memory: max_memory, simd: simd)
      end

      # Saves the image. +quality+, +interlace+ and +optimize_coding+ are used
      # for JPEG and +compression+ (0-9) for PNG, as libvips' jpegsave and
      # pngsave take them. Other saver options are ignored. Metadata is never
      # written, so the output is always stripped.
      def self.save_image(image, path, format = nil, quality: nil, compression: nil, interlace: false,
                          optimize_coding: false, **_options)
        image.write(path, format: format, quality: quality, compression: compression,
                          interlace: interlace, optimize_coding: optimize_coding)
      end

      # Resizes the image to not be larger than the specified dimensions.
      def resize_to_limit(width, height, **options)
        width, height = default_dimensions(width, height)
        return image if image.width <= width && image.height <= height

        resize_to_fit(width, height, **options)
      end

      # Resizes the image to fit within the specified dimensions.
      def resize_to_fit(width, height, **options)
        width, height = default_dimensions(width, height)
        scale = [Rational(width, image.width), Rational(height, image.height)].min
        thumbnail(image, *scaled_size(scale), **options)
      end

      # Resizes the image to fill the specified dimensions, cropping the
      # excess. +crop+ (or +gravity+) chooses which part is kept.
      def resize_to_fill(width, height, crop: :centre, gravity: nil, **options)
        scale = [Rational(width, image.width), Rational(height, image.height)].max
        resized = thumbnail(image, *scaled_size(scale).zip([width, height]).map(&:max), **options)
        left, top = gravity_offset(gravity || crop, width, height, resized.width, resized.height)
        resized.crop(-left, -top, width, height)
      end

      # Resizes the image to fit within the specified dimensions and fills
      # the remaining area with +background+ (transparent by default when
      # the image has alpha or +alpha: true+, black otherwise).
      def resize_and_pad(width, height, gravity: "centre", background: nil, alpha: nil, **options)
        resized = resize_to_fit(width, height, **options)
        color = parse_color(background) ||
                (alpha || resized.has_alpha? ? [0, 0, 0, 0] : [0, 0, 0])
        left, top = gravity_offset(gravity, width, height, resized.width, resized.height)
        resized.embed(width, height, left, top, color)
      end

      # Resizes the image to cover the specified dimensions, without
      # cropping the excess.
      def resize_to_cover(width, height, **options)
        scale = [Rational(width, image.width), Rational(height, image.height)].max
        thumbnail(image, *scaled_size(scale), **options)
      end

      # Rotates the image by a multiple of 90 degrees (clockwise).
      def rotate(degrees, **_options)
        case degrees.to_i % 360
        when 0   then image
        when 90  then image.rotate90
        when 180 then image.rotate180
        when 270 then image.rotate270
        else
          raise Error, "rotate only supports multiples of 90 degrees (got #{degrees})"
        end
      end

      # Crops the image. Same arguments as libvips' crop.
      def crop(left, top, width, height)
        image.crop(left, top, width, height)
      end

      # Flips the image. +direction+ is :horizontal or :vertical.
      def flip(direction = :horizontal)
        case direction.to_s
        when "horizontal" then image.flip_horizontal
        when "vertical"   then image.flip_vertical
        else raise Error, "unknown flip direction: #{direction.inspect}"
        end
      end

      # Gaussian blur.
      def blur(sigma = 1.0)
        image.blur(sigma.to_f)
      end

      # Unsharp mask.
      def sharpen(sigma = 1.0, threshold = 0)
        image.sharpen(sigma.to_f, threshold.to_i)
      end

      # Metadata is never written, so this is a no-op (kept for
      # compatibility with code written for MiniMagick/libvips).
      def strip(*)
        image
      end

      private

      def thumbnail(img, width, height, sharpen: nil)
        img = img.resize(width, height) unless img.width == width && img.height == height
        img = img.sharpen(0.5, 0) if sharpen
        img
      end

      def scaled_size(scale)
        [[(image.width * scale).round, 1].max, [(image.height * scale).round, 1].max]
      end

      # Allows omitting one dimension.
      def default_dimensions(width, height)
        raise Error, "either width or height must be specified" unless width || height

        [width || MAX_DIMENSION, height || MAX_DIMENSION]
      end

      # Returns the offset of the inner box within the outer box.
      def gravity_offset(gravity, outer_width, outer_height, inner_width, inner_height)
        dx = outer_width - inner_width
        dy = outer_height - inner_height
        name = gravity.to_s.downcase.delete("-_")

        left =
          if name.include?("west") then 0
          elsif name.include?("east") then dx
          else dx / 2
          end
        top =
          if name.include?("north") then 0
          elsif name.include?("south") then dy
          else dy / 2
          end
        [left, top]
      end

      MAX_DIMENSION = 1 << 30

      NAMED_COLORS = {
        "black"       => [0, 0, 0],
        "white"       => [255, 255, 255],
        "transparent" => [0, 0, 0, 0],
      }.freeze

      def parse_color(color)
        case color
        when nil then nil
        when Array then color.map { |c| c.to_i.clamp(0, 255) }
        when /\A#(\h{2})(\h{2})(\h{2})(\h{2})?\z/ then $~.captures.compact.map(&:hex)
        when /\A#(\h)(\h)(\h)\z/ then $~.captures.map { |c| (c * 2).hex }
        else
          NAMED_COLORS.fetch(color.to_s.downcase) do
            raise Error, "unsupported color: #{color.inspect}"
          end
        end
      end
    end
  end
end
