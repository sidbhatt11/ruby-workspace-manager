# frozen_string_literal: true

require "spec_helper"

RSpec.describe "Rwm encoding helpers" do
  describe ".nul_split" do
    it "returns UTF-8 paths from output tagged US-ASCII" do
      output = "libs/a/café.rb\0libs/b/x.rb\0".b.force_encoding(Encoding::US_ASCII)

      paths = Rwm.nul_split(output)

      expect(paths).to eq(["libs/a/café.rb", "libs/b/x.rb"])
      expect(paths.map(&:encoding).uniq).to eq([Encoding::UTF_8])
    end

    it "does not raise on a name that is not valid UTF-8" do
      output = "libs/a/\xFFname.rb\0".b

      paths = Rwm.nul_split(output)

      expect(paths.size).to eq(1)
      expect(paths.first).to start_with("libs/a/")
    end
  end
end
