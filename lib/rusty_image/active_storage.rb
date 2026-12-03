# frozen_string_literal: true

require "active_storage"
require "image_processing/rusty_image"

module ActiveStorage
  module Transformers
    # Variant transformer that uses ImageProcessing::RustyImage.
    class RustyImage < ImageProcessingTransformer
      def processor
        ImageProcessing::RustyImage
      end
    end
  end

  # Extracts width and height of images using RustyImage (reads only the
  # header). EXIF orientation is already taken into account.
  class Analyzer::ImageAnalyzer::RustyImage < Analyzer::ImageAnalyzer
    def self.accept?(blob)
      super && ActiveStorage.variant_processor.to_s == "rusty_image"
    end

    def metadata
      download_blob_to_tempfile do |file|
        width, height = instrument("rusty_image") do
          ::RustyImage::Image.dimensions(file.path)
        end
        { width: width, height: height }
      end
    rescue ::RustyImage::Error => error
      logger.info "Skipping image analysis because RustyImage doesn't support the file: #{error.message}"
      {}
    end
  end
end

module RustyImage
  module ActiveStorage
    # Registers the transformer and the analyzer to Active Storage.
    def self.install!
      if ::ActiveStorage.respond_to?(:variant_transformer=)
        ::ActiveStorage.variant_transformer = ::ActiveStorage::Transformers::RustyImage
      end

      analyzer = ::ActiveStorage::Analyzer::ImageAnalyzer::RustyImage
      ::ActiveStorage.analyzers = [analyzer, *::ActiveStorage.analyzers] unless ::ActiveStorage.analyzers.include?(analyzer)
    end
  end
end
