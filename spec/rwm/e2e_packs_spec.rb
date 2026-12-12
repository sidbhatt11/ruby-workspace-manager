# frozen_string_literal: true

require "spec_helper"
require "rubygems/package"

# The end-to-end suite bundles offline from e2e/packs, on every Ruby rwm
# supports. A refresh that drops a gem or picks a version too new for the
# oldest Ruby would only show up there, on one CI leg, as a resolution error.
RSpec.describe "e2e/packs" do
  root = File.expand_path("../..", __dir__)
  packs = Dir[File.join(root, "e2e", "packs", "vendor", "cache", "*.gem")].map { |path| Gem::Package.new(path).spec }
  oldest_ruby = Gem::Specification.load(File.join(root, "ruby_workspace_manager.gemspec"))
                                  .required_ruby_version.requirements.first.last

  it "has every gem the packs lockfile resolves to" do
    lock = Bundler::LockfileParser.new(File.read(File.join(root, "e2e", "packs", "Gemfile.lock")))

    expect(packs.map(&:name).uniq).to match_array(lock.specs.map(&:name).uniq)
  end

  it "has, for every gem, a build that installs on the oldest Ruby rwm supports (#{oldest_ruby})" do
    unsupported = packs.group_by(&:name).reject do |_, builds|
      builds.any? { |spec| spec.required_ruby_version.satisfied_by?(oldest_ruby) }
    end

    expect(unsupported.keys).to be_empty
  end
end
