# frozen_string_literal: true

require "image_processing/rusty_image"

RSpec.describe ImageProcessing::RustyImage do
  let(:source) { fixture("source.png", width: 400, height: 200) }

  def dims(result)
    RustyImage::Image.dimensions(result.path)
  end

  it "returns a tempfile with the source format by default" do
    result = described_class.source(source).resize_to_limit(100, 100).call
    expect(result).to be_a(Tempfile)
    expect(File.extname(result.path)).to eq ".png"
    expect(dims(result)).to eq [100, 50]
  end

  it "resize_to_limit does not upscale" do
    expect(dims(described_class.source(source).resize_to_limit(800, 800).call)).to eq [400, 200]
    expect(dims(described_class.source(source).resize_to_limit(nil, 50).call)).to eq [100, 50]
  end

  it "resize_to_fit" do
    expect(dims(described_class.source(source).resize_to_fit(800, 800).call)).to eq [800, 400]
    expect(dims(described_class.source(source).resize_to_fit(100, nil).call)).to eq [100, 50]
  end

  it "resize_to_fill" do
    result = described_class.source(source).resize_to_fill(100, 100).call(save: false)
    expect(result.size).to eq [100, 100]
    expect(color_close?(result.pixel(10, 50), [255, 0, 0])).to be true
    expect(color_close?(result.pixel(90, 50), [0, 0, 255])).to be true

    west = described_class.source(source).resize_to_fill(100, 100, gravity: "west").call(save: false)
    expect(color_close?(west.pixel(90, 50), [255, 0, 0])).to be true
  end

  it "resize_and_pad" do
    result = described_class.source(source).resize_and_pad(100, 100, background: [0, 255, 0]).call(save: false)
    expect(result.size).to eq [100, 100]
    expect(result.pixel(50, 5)).to eq [0, 255, 0, 255]
    expect(color_close?(result.pixel(10, 50), [255, 0, 0])).to be true

    transparent = described_class.source(source).resize_and_pad(100, 100, alpha: true).call(save: false)
    expect(transparent.pixel(50, 5)).to eq [0, 0, 0, 0]

    north = described_class.source(source).resize_and_pad(100, 100, gravity: "north", background: "#fff").call(save: false)
    expect(north.pixel(50, 95)).to eq [255, 255, 255, 255]
  end

  it "resize_to_cover" do
    expect(dims(described_class.source(source).resize_to_cover(100, 100).call)).to eq [200, 100]
  end

  it "rotate, crop, flip and other operations" do
    pipeline = described_class.source(source)
    expect(dims(pipeline.rotate(90).call)).to eq [200, 400]
    expect(dims(pipeline.crop(0, 0, 50, 60).call)).to eq [50, 60]
    expect(pipeline.flip(:horizontal).call(save: false).pixel(0, 0)).to eq [0, 0, 255, 255]
    expect(dims(pipeline.grayscale.blur(2).sharpen.strip.call)).to eq [400, 200]
    expect { pipeline.rotate(45).call }.to raise_error(ImageProcessing::Error)
  end

  it "converts format and passes quality" do
    result = described_class.source(source).convert("jpg").saver(quality: 90).resize_to_limit(50, 50).call
    expect(File.extname(result.path)).to eq ".jpg"
    expect(File.binread(result.path, 2).bytes).to eq [0xFF, 0xD8]

    webp = described_class.source(source).convert("webp").call
    expect(File.binread(webp.path, 12)[8, 4]).to eq "WEBP"
  end

  it "passes compression for PNG" do
    pipeline = described_class.source(source).convert("png").blur(4)
    fast = pipeline.call
    best = pipeline.saver(compression: 9).call
    expect(File.size(best.path)).to be < File.size(fast.path)
  end

  it "passes interlace and optimize_coding for JPEG" do
    pipeline = described_class.source(source).convert("jpg").blur(4)
    plain = File.binread(pipeline.call.path)
    progressive = File.binread(pipeline.saver(interlace: true, optimize_coding: true).call.path)
    expect(plain).to include("\xFF\xC0".b)
    expect(progressive).to include("\xFF\xC2".b)
  end

  it "saves to a destination" do
    destination = File.join(tmpdir, "out.gif")
    described_class.source(source).resize_to_limit(10, 10).call(destination: destination)
    expect(File.binread(destination, 3)).to eq "GIF"
  end

  it "accepts apply() as Active Storage does" do
    result = described_class.source(source).loader(page: 0).convert("png")
                            .apply([[:resize_to_limit, [120, 120]]]).call
    expect(dims(result)).to eq [120, 60]
  end

  it "auto-rotates by EXIF orientation" do
    path = jpeg_with_orientation("rot.jpg", 6)
    expect(dims(described_class.source(path).resize_to_limit(100, 100).call)).to eq [20, 40]
  end

  it "rejects dangerous operations" do
    expect { described_class.source(source).apply(instance_eval: "1").call }.to raise_error(ArgumentError)
  end

  it "valid_image?" do
    bad = File.join(tmpdir, "bad.png")
    File.write(bad, "x")
    expect(described_class.valid_image?(File.open(source))).to be true
    expect(described_class.valid_image?(File.open(bad))).to be false
  end
end
