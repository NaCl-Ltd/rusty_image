# frozen_string_literal: true

# Boots a minimal Rails application configured to use RustyImage for Active
# Storage. Loaded in a separate process by spec/active_storage_spec.rb.
require "rails"
require "active_record/railtie"
require "active_storage/engine"
require "rusty_image"

class RustyImageTestApp < Rails::Application
  config.root = File.expand_path("../..", __dir__)
  config.eager_load = false
  config.logger = Logger.new(nil)
  config.secret_key_base = "test"
  config.active_storage.service = :test
  config.active_storage.service_configurations = { test: { service: "Disk", root: Dir.mktmpdir } }
  config.active_storage.variant_processor = :rusty_image
end

Rails.application.initialize!
