# frozen_string_literal: true

require "spec_helper"
require "rubygems/package"
require_relative "../../e2e/packs/checksums"

# The end-to-end suite bundles offline from e2e/packs, on every Ruby rwm
# supports. A refresh that drops a gem or picks a version too new for the
# oldest Ruby would only show up there, on one CI leg, as a resolution error.
RSpec.describe "e2e/packs" do
  root = File.expand_path("../..", __dir__)
  packs = Dir[File.join(root, "e2e", "packs", "vendor", "cache", "*.gem")].map { |path| Gem::Package.new(path).spec }
  oldest_ruby = Gem::Specification.load(File.join(root, "ruby_workspace_manager.gemspec"))
                                  .required_ruby_version.requirements.first.last

  it "has exactly the gems its lockfile lists, each matching the lockfile's checksum" do
    expect(E2EPacks.problems).to be_empty
  end

  describe "the checksum check" do
    # A copy of the packs to tamper with.
    around do |example|
      Dir.mktmpdir do |dir|
        @cache = File.join(dir, "cache")
        FileUtils.cp_r(E2EPacks::CACHE, @cache)
        @lockfile = File.join(dir, "Gemfile.lock")
        FileUtils.cp(E2EPacks::LOCKFILE, @lockfile)
        example.run
      end
    end

    def problems = E2EPacks.problems(cache: @cache, lockfile: @lockfile)

    it "passes the packs as committed" do
      expect(problems).to be_empty
    end

    it "flags a changed byte" do
      File.open(File.join(@cache, "rake-13.4.2.gem"), "ab") { |f| f.write("x") }

      expect(problems).to contain_exactly(start_with("rake-13.4.2.gem: sha256"))
    end

    it "flags an extra file whatever its extension or case, so nothing unchecked reaches the mirror" do
      FileUtils.cp(File.join(@cache, "rake-13.4.2.gem"), File.join(@cache, "rspec-9.9.9.GEM"))

      expect(problems).to contain_exactly("rspec-9.9.9.GEM: in vendor/cache but not in Gemfile.lock")
      expect(E2EPacks.check(cache: @cache, lockfile: @lockfile).first.keys).not_to include("rspec-9.9.9.GEM")
    end

    it "flags a CHECKSUMS entry that is not a plain file name" do
      File.write(@lockfile, File.read(@lockfile).sub("CHECKSUMS\n", "CHECKSUMS\n  ../x (1) sha256=#{"0" * 64}\n"))

      expect(problems).to include("../x-1.gem: not a plain file name")
    end

    it "flags a gem listed twice in CHECKSUMS" do
      lines = File.read(@lockfile).lines
      rake = lines.find { |line| line.start_with?("  rake (") }
      File.write(@lockfile, lines.flat_map { |line| line == rake ? [line, line] : [line] }.join)

      expect(problems).to contain_exactly("rake-13.4.2.gem: listed more than once in CHECKSUMS")
    end
  end

  it "has, for every gem, a build that installs on the oldest Ruby rwm supports (#{oldest_ruby})" do
    unsupported = packs.group_by(&:name).reject do |_, builds|
      builds.any? { |spec| spec.required_ruby_version.satisfied_by?(oldest_ruby) }
    end

    expect(unsupported.keys).to be_empty
  end
end
