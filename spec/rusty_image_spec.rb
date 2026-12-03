# frozen_string_literal: true

RSpec.describe RustyImage do
  it "has a version number" do
    expect(RustyImage::VERSION).not_to be nil
  end

  it "can call into Rust" do
    result = RustyImage.hello("world")

    expect(result).to be("Hello earth, from Rust!")
  end
end
