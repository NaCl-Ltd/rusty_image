# frozen_string_literal: true

require "rusty_image"
require "tmpdir"
require "zlib"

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

  # The Display P3 profile, as moxcms encodes ColorProfile::new_display_p3.
  def display_p3_icc
    File.binread(File.join(__dir__, "fixtures", "display-p3.icc"))
  end

  # Writes a solid RGB PNG of the given bit depth (8 or 16; the color is
  # given in 8 bits either way) with the ICC profile in an iCCP chunk.
  def png_with_icc(name, rgb, icc, depth: 8, width: 4, height: 4)
    png(name, Array.new(width * height, rgb), width: width, height: height, depth: depth, icc: icc)
  end

  # Writes a PNG from rows of pixels given in 8 bits: each pixel is [r, g, b]
  # or, for RGBA, [r, g, b, a]. With depth: 16 each value is scaled up, so
  # 255 becomes 65535.
  def png(name, pixels, width:, height:, depth: 8, icc: nil)
    chunk = ->(type, data) { [data.bytesize].pack("N") + type + data + [Zlib.crc32(type + data)].pack("N") }
    channels = pixels.first.size
    samples = depth == 16 ? ->(px) { px.map { _1 * 257 }.pack("n*") } : ->(px) { px.pack("C*") }
    raw = pixels.each_slice(width).map { |row| "\0".b + row.map(&samples).join }.join
    png = "\x89PNG\r\n\x1a\n".b +
          chunk.("IHDR", [width, height, depth, channels == 4 ? 6 : 2, 0, 0, 0].pack("NNCCCCC")) +
          (icc ? chunk.("iCCP", "P3\0\0".b + Zlib::Deflate.deflate(icc)) : "".b) +
          chunk.("IDAT", Zlib::Deflate.deflate(raw)) +
          chunk.("IEND", "".b)
    path = File.join(tmpdir, name)
    File.binwrite(path, png)
    path
  end

  # Writes a solid JPEG with the ICC profile in an APP2 segment.
  def jpeg_with_icc(name, rgb, icc)
    data = File.binread(fixture("plain-#{name}", width: 8, height: 8, color: rgb))
    payload = "ICC_PROFILE\0".b + [1, 1].pack("CC") + icc
    app2 = "\xFF\xE2".b + [payload.bytesize + 2].pack("n") + payload
    path = File.join(tmpdir, name)
    File.binwrite(path, data.byteslice(0, 2) + app2 + data.byteslice(2..))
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
