# frozen_string_literal: true

require "spec_helper"

RSpec.describe "CHANGELOG.md" do
  let(:changelog) { File.read(File.expand_path("../../CHANGELOG.md", __dir__)) }
  let(:released) { changelog.scan(/^## \[(\d+\.\d+\.\d+)\]/).flatten }
  let(:links) { changelog.scan(/^\[([^\]]+)\]: (\S+)$/).to_h }

  it "has a link definition for every released version" do
    expect(released - links.keys).to be_empty
  end

  it "compares Unreleased against the newest released version" do
    expect(links["Unreleased"]).to end_with("/compare/v#{released.first}...HEAD")
  end

  it "lists the current gem version as the newest release" do
    expect(released.first).to eq(Rwm::VERSION)
  end
end
