# frozen_string_literal: true

require "rusty_image"
require "tmpdir"

module ImageHelpers
  def tmpdir
    @tmpdir ||= Dir.mktmpdir("rusty_image")
  end

  # Writes a width x height image whose left half is red and right half is
  # blue, so that orientation can be verified.
  def fixture(name, width: 40, height: 20, color: nil)
    path = File.join(tmpdir, name)
    if color
      image = RustyImage::Image.new(width, height, color)
    else
      left  = RustyImage::Image.new(width / 2, height, [255, 0, 0])
      image = left.embed(width, height, 0, 0, [0, 0, 255])
    end
    image.write(path)
    path
  end

  # Writes a JPEG with an EXIF orientation tag.
  def jpeg_with_orientation(name, orientation, width: 40, height: 20)
    data = File.binread(fixture("plain-#{name}", width: width, height: height))
    tiff = "MM".b + [42, 8].pack("nN") + [1].pack("n") +
           [0x0112, 3, 1, orientation, 0].pack("nnNnn") + [0].pack("N")
    payload = "Exif\0\0".b + tiff
    app1 = "\xFF\xE1".b + [payload.bytesize + 2].pack("n") + payload
    path = File.join(tmpdir, name)
    File.binwrite(path, data.byteslice(0, 2) + app1 + data.byteslice(2..))
    path
  end

  def color_close?(actual, expected, tolerance = 40)
    actual.first(3).zip(expected).all? { |a, e| (a - e).abs <= tolerance }
  end
end

RSpec.configure do |config|
  # Enable flags like --only-failures and --next-failure
  config.example_status_persistence_file_path = ".rspec_status"

  # Disable RSpec exposing methods globally on `Module` and `main`
  config.disable_monkey_patching!

  config.expect_with :rspec do |c|
    c.syntax = :expect
  end

  config.include ImageHelpers
  config.after do
    FileUtils.remove_entry(@tmpdir) if @tmpdir
  end
end
