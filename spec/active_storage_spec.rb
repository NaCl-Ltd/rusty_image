# frozen_string_literal: true

require "open3"
require "rbconfig"

RSpec.describe "Active Storage integration" do
  def run_in_rails(code)
    script = <<~RUBY
      require_relative #{File.expand_path("support/rails_app", __dir__).inspect}
      #{code}
    RUBY
    out, err, status = Open3.capture3(RbConfig.ruby, "-Ilib", "-e", script)
    raise "subprocess failed:\n#{err}" unless status.success?

    out
  end

  it "registers the transformer and the analyzer" do
    out = run_in_rails(<<~RUBY)
      puts ActiveStorage.variant_transformer
      puts ActiveStorage.analyzers.first
    RUBY
    expect(out.lines.map(&:chomp)).to eq [
      "ActiveStorage::Transformers::RustyImage",
      "ActiveStorage::Analyzer::ImageAnalyzer::RustyImage",
    ]
  end

  it "transforms images" do
    source = fixture("source.jpg", width: 400, height: 200)
    out = run_in_rails(<<~RUBY)
      transformer = ActiveStorage.variant_transformer.new(resize_to_limit: [100, 100])
      File.open(#{source.inspect}) do |file|
        transformer.transform(file, format: "png") do |output|
          p RustyImage::Image.dimensions(output.path)
          p File.binread(output.path, 4).bytes
        end
      end
    RUBY
    expect(out.lines.map(&:chomp)).to eq ["[100, 50]", "[137, 80, 78, 71]"]
  end

  it "analyzes images" do
    source = jpeg_with_orientation("rot.jpg", 6, width: 40, height: 20)
    out = run_in_rails(<<~RUBY)
      blob = Struct.new(:path) do
        def image? = true
        def video? = false
        def audio? = false
        def open(tmpdir: nil) = File.open(path) { |f| yield f }
      end.new(#{source.inspect})
      analyzer = ActiveStorage.analyzers.find { |a| a.accept?(blob) }
      p analyzer
      p analyzer.new(blob).metadata
    RUBY
    expect(out.lines.map(&:chomp)).to eq [
      "ActiveStorage::Analyzer::ImageAnalyzer::RustyImage",
      { width: 20, height: 40 }.inspect,
    ]
  end
end
