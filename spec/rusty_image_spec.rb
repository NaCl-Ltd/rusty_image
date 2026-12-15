# frozen_string_literal: true

RSpec.describe RustyImage::Image do
  it "has a version number" do
    expect(RustyImage::VERSION).not_to be nil
  end

  %w[png jpg gif webp].each do |format|
    it "writes and reads #{format}" do
      path = fixture("a.#{format}")
      image = described_class.open(path)
      expect(image.size).to eq [40, 20]
      expect(color_close?(image.pixel(5, 10), [255, 0, 0])).to be true
      expect(color_close?(image.pixel(35, 10), [0, 0, 255])).to be true
    end
  end

  it "detects the format from content, not extension" do
    path = fixture("a.png")
    renamed = File.join(tmpdir, "image.bin")
    File.rename(path, renamed)
    expect(described_class.open(renamed).size).to eq [40, 20]
  end

  it "raises RustyImage::Error for invalid files" do
    path = File.join(tmpdir, "bad.png")
    File.write(path, "not an image")
    expect { described_class.open(path) }.to raise_error(RustyImage::Error)
    expect { described_class.open(File.join(tmpdir, "missing.png")) }.to raise_error(RustyImage::Error)
  end

  describe "input formats" do
    def write_file(name, data)
      File.join(tmpdir, name).tap { File.binwrite(_1, data) }
    end

    it "decides the format from the content, whatever the extension says" do
      png = write_file("really-a-png.jpg", File.binread(fixture("a.png")))
      expect(described_class.open(png).size).to eq [40, 20]
      expect(described_class.dimensions(png)).to eq [40, 20]
    end

    {
      "a text file named .png" => ["bad.png", "not an image"],
      "an empty file" => ["empty.jpg", ""],
      "a BMP" => ["a.bmp", "BM".b + "\0".b * 60],
      "a TIFF" => ["a.tif", "II*\0".b + "\0".b * 60],
      "a RIFF file that is not WebP" => ["a.webp", "RIFF\0\0\0\0WAVE".b + "\0".b * 60]
    }.each do |label, (name, data)|
      it "raises UnsupportedFormatError for #{label}" do
        path = write_file(name, data)
        expect { described_class.open(path) }.to raise_error(RustyImage::UnsupportedFormatError, /not a JPEG, PNG/)
        expect { described_class.dimensions(path) }.to raise_error(RustyImage::UnsupportedFormatError)
      end
    end

    # A baseline JPEG with its start of frame marker (FF C0) and the
    # precision byte after the segment length changed.
    def jpeg_with_sof(name, marker: 0xC0, precision: 8)
      data = File.binread(fixture("plain-#{name}"))
      sof = data.index("\xFF\xC0".b)
      data.setbyte(sof + 1, marker)
      data.setbyte(sof + 4, precision)
      write_file(name, data)
    end

    {
      "12 bits per sample" => [{ precision: 12 }, /12 bits per sample/],
      "arithmetic coding" => [{ marker: 0xC9 }, /not supported|cannot/i],
      "lossless coding" => [{ marker: 0xC3 }, /not supported|cannot/i]
    }.each do |label, (sof, message)|
      it "raises UnsupportedFormatError for a JPEG with #{label}" do
        path = jpeg_with_sof("#{label.tr(" ", "-")}.jpg", **sof)
        expect { described_class.open(path) }.to raise_error(RustyImage::UnsupportedFormatError, message)
        expect { described_class.dimensions(path) }.to raise_error(RustyImage::UnsupportedFormatError)
      end
    end

    it "raises Error, not UnsupportedFormatError, for a broken image in a supported format" do
      png = write_file("broken.png", File.binread(fixture("a.png")).byteslice(0, 20))
      jpeg = write_file("broken.jpg", File.binread(fixture("a.jpg")).byteslice(0, 30))
      [png, jpeg].each do |path|
        expect { described_class.open(path) }.to raise_error(RustyImage::Error) { |e|
          expect(e).not_to be_a(RustyImage::UnsupportedFormatError)
        }
      end
    end

    it "raises Error, not UnsupportedFormatError, for a missing file" do
      expect { described_class.open(File.join(tmpdir, "missing.png")) }.to raise_error(RustyImage::Error) { |e|
        expect(e).not_to be_a(RustyImage::UnsupportedFormatError)
      }
    end

    it "is an Error" do
      expect(RustyImage::UnsupportedFormatError.ancestors).to include RustyImage::Error
    end
  end

  it "raises for unsupported output formats" do
    image = described_class.new(2, 2, [0, 0, 0])
    expect { image.write(File.join(tmpdir, "a.tiff")) }.to raise_error(RustyImage::Error, /unsupported/)
  end

  it "applies EXIF orientation" do
    path = jpeg_with_orientation("rot.jpg", 6) # rotate 90 CW
    image = described_class.open(path)
    expect(image.size).to eq [20, 40]
    expect(color_close?(image.pixel(10, 5), [255, 0, 0])).to be true
    expect(color_close?(image.pixel(10, 35), [0, 0, 255])).to be true

    expect(described_class.open(path, autorot: false).size).to eq [40, 20]
    expect(described_class.dimensions(path)).to eq [20, 40]
  end

  describe "JPEG" do
    it "decodes a gray JPEG as gray" do
      path = File.join(tmpdir, "gray.jpg")
      described_class.new(8, 8, [200, 100, 50]).grayscale.write(path)
      image = described_class.open(path)
      expect(image.has_alpha?).to be false
      r, g, b, a = image.pixel(1, 1)
      expect([r == g && g == b, a]).to eq [true, 255]
    end

    it "decodes a JPEG wider than tall at any size" do
      path = fixture("odd.jpg", width: 33, height: 17)
      image = described_class.open(path)
      expect(image.size).to eq [33, 17]
      expect(color_close?(image.pixel(2, 8), [255, 0, 0])).to be true
      expect(color_close?(image.pixel(30, 8), [0, 0, 255])).to be true
    end

    it "decodes the same image with simd: true" do
      path = fixture("simd.jpg", width: 64, height: 48)
      scalar = described_class.open(path)
      simd = described_class.open(path, simd: true)
      expect(simd.size).to eq scalar.size
      [[3, 3], [40, 20], [63, 47]].each do |x, y|
        expect(color_close?(simd.pixel(x, y), scalar.pixel(x, y), 2)).to be true
      end
    end

    it "raises RustyImage::Error, not LimitError, for a broken JPEG" do
      data = File.binread(fixture("a.jpg"))
      path = File.join(tmpdir, "broken.jpg")
      File.binwrite(path, data.byteslice(0, 30))
      expect { described_class.open(path) }.to raise_error(RustyImage::Error) { |e|
        expect(e).not_to be_a(RustyImage::LimitError)
      }
    end
  end

  it "flattens alpha onto white when saving as JPEG" do
    path = File.join(tmpdir, "a.jpg")
    described_class.new(4, 4, [0, 0, 0, 0]).write(path)
    expect(color_close?(described_class.open(path).pixel(1, 1), [255, 255, 255], 5)).to be true
  end

  it "resizes, crops, rotates and embeds" do
    image = described_class.open(fixture("a.png"))
    expect(image.resize(10, 5).size).to eq [10, 5]
    expect(image.crop(20, 0, 20, 20).pixel(0, 0)).to eq [0, 0, 255, 255]
    expect(image.rotate90.size).to eq [20, 40]
    expect(image.flip_horizontal.pixel(0, 0)).to eq [0, 0, 255, 255]
    padded = image.embed(50, 30, 5, 5, [0, 255, 0, 0])
    expect(padded.size).to eq [50, 30]
    expect(padded.pixel(0, 0)).to eq [0, 255, 0, 0]
    expect { image.crop(30, 0, 20, 20) }.to raise_error(ArgumentError)
  end

  it "downscales large images" do
    image = described_class.new(4000, 3000, [10, 20, 30]).resize(400, 300)
    expect(image.size).to eq [400, 300]
    expect(color_close?(image.pixel(200, 150), [10, 20, 30], 2)).to be true
  end

  describe "writing JPEG" do
    # The start of frame marker: C0 is baseline and C2 progressive. Its
    # segment holds the number of color components after the dimensions.
    sof = lambda do |data|
      i = data.index(/\xFF[\xC0\xC2]/n)
      { progressive: data.getbyte(i + 1) == 0xC2, components: data.getbyte(i + 9) }
    end

    let(:photo) { described_class.open(fixture("a.png", width: 400, height: 300)).blur(4) }

    it "writes baseline JPEG by default and progressive with interlace: true" do
      expect(sof.(photo.to_blob("jpg"))[:progressive]).to be false
      expect(sof.(photo.to_blob("jpg", interlace: true))[:progressive]).to be true
      path = File.join(tmpdir, "progressive.jpg")
      File.binwrite(path, photo.to_blob("jpg", interlace: true))
      expect(color_close?(described_class.open(path).pixel(20, 150), photo.pixel(20, 150), 6)).to be true
    end

    it "is smaller with optimize_coding: true" do
      plain = photo.to_blob("jpg", quality: 85)
      optimized = photo.to_blob("jpg", quality: 85, optimize_coding: true)
      expect(optimized.bytesize).to be < plain.bytesize
    end

    it "optimizes the Huffman tables of a progressive JPEG, as libjpeg does" do
      expect(photo.to_blob("jpg", interlace: true)).to eq photo.to_blob("jpg", interlace: true, optimize_coding: true)
    end

    it "writes a gray image as a gray JPEG" do
      expect(sof.(photo.to_blob("jpg"))[:components]).to eq 3
      expect(sof.(photo.grayscale.to_blob("jpg"))[:components]).to eq 1
    end

    it "lowers the size with the quality" do
      sizes = [95, 75, 50].map { photo.to_blob("jpg", quality: _1).bytesize }
      expect(sizes).to eq sizes.sort.reverse
    end
  end

  describe "#to_blob" do
    it "returns the bytes #write writes, as a binary String" do
      image = described_class.open(fixture("a.png"))
      %w[jpg png gif webp].each do |format|
        path = File.join(tmpdir, "blob.#{format}")
        image.write(path)
        blob = image.to_blob(format)
        expect(blob.encoding).to eq Encoding::BINARY
        expect(blob).to eq File.binread(path)
      end
    end

    it "raises for unsupported formats" do
      expect { described_class.new(2, 2, [0, 0, 0]).to_blob("tiff") }.to raise_error(RustyImage::Error, /unsupported/)
    end
  end

  describe "writing PNG" do
    # The bit depth and color type in the IHDR chunk: color type 0 is gray,
    # 2 RGB, 4 gray with alpha and 6 RGBA.
    ihdr = ->(path) { File.binread(path, 26).byteslice(24, 2).unpack("CC") }

    it "drops an alpha channel that is fully opaque" do
      path = File.join(tmpdir, "opaque.png")
      described_class.new(4, 4, [10, 20, 30]).embed(4, 4, 0, 0, [0, 0, 0, 0]).write(path)
      expect(ihdr.(path)).to eq [8, 2]
      expect(described_class.open(path).pixel(1, 1)).to eq [10, 20, 30, 255]
    end

    it "keeps an alpha channel that is not fully opaque" do
      path = File.join(tmpdir, "translucent.png")
      described_class.new(3, 4, [10, 20, 30]).embed(4, 4, 0, 0, [0, 0, 0, 0]).write(path)
      expect(ihdr.(path)).to eq [8, 6]
      expect(described_class.open(path).pixel(3, 1)).to eq [0, 0, 0, 0]
    end

    it "keeps the bit depth and gray when dropping the alpha channel" do
      path = File.join(tmpdir, "opaque16.png")
      source = png("source16.png", Array.new(4, [10, 20, 30, 255]), width: 2, height: 2, depth: 16)
      described_class.open(source).write(path)
      expect(ihdr.(path)).to eq [16, 2]

      gray = File.join(tmpdir, "gray.png")
      described_class.new(4, 4, [10, 20, 30]).embed(4, 4, 0, 0, [0, 0, 0, 0]).grayscale.write(gray)
      expect(ihdr.(gray)).to eq [8, 0]
    end

    it "takes the compression level" do
      image = described_class.open(fixture("a.png", width: 400, height: 300)).resize(400, 300).blur(4)
      sizes = [0, nil, 9].to_h do |level|
        path = File.join(tmpdir, "level-#{level.inspect}.png")
        image.write(path, compression: level)
        [level, File.size(path)]
      end
      expect(sizes[0]).to be > sizes[nil]
      expect(sizes[9]).to be < sizes[nil]
      expect(described_class.open(File.join(tmpdir, "level-9.png")).pixel(5, 150)).to eq image.pixel(5, 150)
    end

    it "rejects a compression level outside 0 to 9" do
      image = described_class.new(2, 2, [0, 0, 0])
      expect { image.write(File.join(tmpdir, "a.png"), compression: 10) }.to raise_error(ArgumentError)
    end
  end

  describe "#opaque?" do
    it "is true without an alpha channel" do
      image = described_class.new(4, 4, [10, 20, 30])
      expect([image.has_alpha?, image.opaque?]).to eq [false, true]
    end

    it "is true for an alpha channel that is fully opaque" do
      image = described_class.new(4, 4, [10, 20, 30]).embed(4, 4, 0, 0, [0, 0, 0, 0])
      expect([image.has_alpha?, image.opaque?]).to eq [true, true]
    end

    it "is false when a pixel is not fully opaque" do
      image = described_class.new(3, 4, [10, 20, 30]).embed(4, 4, 0, 0, [0, 0, 0, 254])
      expect(image.opaque?).to be false
      expect(described_class.new(4, 4, [10, 20, 30, 0]).opaque?).to be false
    end

    it "takes the maximum of 16-bit alpha" do
      opaque = png("opaque16.png", Array.new(4, [10, 20, 30, 255]), width: 2, height: 2, depth: 16)
      expect(described_class.open(opaque).opaque?).to be true
      # 254 * 257 is less than the maximum, 65535.
      pixels = [*Array.new(3, [10, 20, 30, 255]), [10, 20, 30, 254]]
      translucent = png("translucent16.png", pixels, width: 2, height: 2, depth: 16)
      expect(described_class.open(translucent).opaque?).to be false
    end
  end

  describe "limits" do
    it "refuses more pixels than max_pixels" do
      path = fixture("a.png", width: 100, height: 100)
      expect { described_class.open(path, max_pixels: 9_999) }
        .to raise_error(RustyImage::LimitError, /100x100 is more than 9999 pixels/)
      expect(described_class.open(path, max_pixels: 10_000).size).to eq [100, 100]
    end

    %w[png jpg gif webp].each do |format|
      it "refuses a #{format} that needs more than max_memory" do
        path = fixture("a.#{format}", width: 100, height: 100)
        bytes = described_class.open(path).has_alpha? ? 40_000 : 30_000
        expect { described_class.open(path, max_memory: bytes - 1) }.to raise_error(RustyImage::LimitError)
        expect(described_class.open(path, max_memory: bytes).size).to eq [100, 100]
      end
    end

    it "refuses a JPEG that claims to be huge before decoding it" do
      # 20000 x 20000 RGB is 1.2 GB, over the 512 MiB default.
      data = File.binread(fixture("a.jpg", width: 16, height: 16))
      sof = data.index("\xFF\xC0".b)
      data[sof + 5, 4] = [20_000, 20_000].pack("nn")
      path = File.join(tmpdir, "huge.jpg")
      File.binwrite(path, data)
      expect { described_class.open(path) }.to raise_error(RustyImage::LimitError, /20000x20000/)
    end

    it "is a RustyImage::Error" do
      expect(RustyImage::LimitError.ancestors).to include RustyImage::Error
    end
  end

  describe "ICC profiles" do
    # Display P3 (200, 100, 50) is about (215, 93, 31) in sRGB.
    p3 = [200, 100, 50]
    srgb = [215, 93, 31]

    it "converts an 8-bit PNG to sRGB" do
      path = png_with_icc("p3.png", p3, display_p3_icc)
      expect(color_close?(described_class.open(path).pixel(1, 1), srgb, 2)).to be true
      expect(described_class.open(path, srgb: false).pixel(1, 1)).to eq [*p3, 255]
    end

    it "converts a 16-bit PNG to sRGB" do
      path = png_with_icc("p3-16.png", p3, display_p3_icc, depth: 16)
      expect(color_close?(described_class.open(path).pixel(1, 1), srgb, 2)).to be true
    end

    it "converts a JPEG to sRGB" do
      path = jpeg_with_icc("p3.jpg", p3, display_p3_icc)
      expect(color_close?(described_class.open(path).pixel(1, 1), srgb, 4)).to be true
      expect(color_close?(described_class.open(path, srgb: false).pixel(1, 1), p3, 4)).to be true
    end

    it "ignores a profile that cannot be read" do
      path = png_with_icc("broken.png", p3, "not a profile")
      expect(described_class.open(path).pixel(1, 1)).to eq [*p3, 255]
    end

    it "does not write the profile" do
      path = File.join(tmpdir, "out.png")
      described_class.open(png_with_icc("p3.png", p3, display_p3_icc)).write(path)
      expect(File.binread(path)).not_to include("iCCP")
    end
  end

  describe "#blurhash" do
    base83 = "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz#$%*+,-.:;=?@[]^_{|}~"
    decode = ->(s) { s.each_char.reduce(0) { |n, c| n * 83 + base83.index(c) } }

    it "encodes the size and the average color" do
      hash = described_class.new(800, 600, [255, 0, 0]).blurhash
      # 1 char of size flag, 1 of max AC, 4 of DC and 2 per AC component.
      expect(hash.length).to eq 4 + 2 * 4 * 3
      expect(decode.(hash[0])).to eq (4 - 1) + (3 - 1) * 9
      dc = decode.(hash[2, 4])
      # The crate converts from linear light with an approximation.
      expect(color_close?([dc >> 16, (dc >> 8) & 0xff, dc & 0xff], [255, 0, 0], 2)).to be true
    end

    it "takes the number of components" do
      image = described_class.open(fixture("a.png"))
      expect(image.blurhash(x_components: 1, y_components: 1).length).to eq 6
      expect(image.blurhash(x_components: 9, y_components: 9).length).to eq 4 + 2 * 81
      expect(image.blurhash).not_to eq described_class.new(40, 20, [255, 0, 0]).blurhash
    end

    it "rejects components outside 1 to 9" do
      image = described_class.new(2, 2, [0, 0, 0])
      expect { image.blurhash(x_components: 0) }.to raise_error(ArgumentError)
      expect { image.blurhash(y_components: 10) }.to raise_error(ArgumentError)
    end
  end
end
