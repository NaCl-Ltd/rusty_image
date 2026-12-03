# frozen_string_literal: true

module RustyImage
  # Enables RustyImage for Active Storage when the application sets
  #
  #   config.active_storage.variant_processor = :rusty_image
  class Railtie < ::Rails::Railtie
    # Active Storage assigns its transformer and analyzers in an
    # after_initialize hook registered by "active_storage.configs", so our
    # hook must be registered after that one to take precedence.
    initializer "rusty_image.active_storage", after: "active_storage.configs" do |app|
      app.config.after_initialize do
        if defined?(::ActiveStorage) && ::ActiveStorage.variant_processor.to_s == "rusty_image"
          require "rusty_image/active_storage"
          RustyImage::ActiveStorage.install!
        end
      end
    end
  end
end
