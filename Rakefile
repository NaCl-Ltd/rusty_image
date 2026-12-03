# frozen_string_literal: true

require "bundler/gem_tasks"
require "rspec/core/rake_task"

RSpec::Core::RakeTask.new(:spec)

require "rb_sys/extensiontask"

task build: :compile

GEMSPEC = Gem::Specification.load("rusty_image.gemspec")

RbSys::ExtensionTask.new("rusty_image", GEMSPEC) do |ext|
  ext.lib_dir = "lib/rusty_image"
end

task default: %i[compile spec]
