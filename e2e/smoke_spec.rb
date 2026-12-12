# frozen_string_literal: true

require_relative "e2e_helper"

RSpec.describe "the installed rwm" do
  it "is the gem built from this checkout, installed in the throwaway gem home" do
    which = E2E.run!("which", "rwm", dir: E2E.home)
    version = Gem::Specification.load(File.join(E2E::ROOT, "ruby_workspace_manager.gemspec")).version.to_s

    expect(which.out.strip).to start_with(E2E.home)
    expect(expect_ok(rwm("version", dir: E2E.home)).out).to eq("rwm #{version}\n")
  end

  it "runs commands with none of the caller's Bundler settings" do
    seen = E2E.run!("env", dir: E2E.home).out.lines.map { |line| line.split("=", 2).first }

    expect(seen.select { |key| key.start_with?("BUNDLE_", "BUNDLER_") })
      .to contain_exactly("BUNDLE_MIRROR__HTTPS://RUBYGEMS__ORG/", "BUNDLE_USER_HOME", "BUNDLE_LOCKFILE_CHECKSUMS")
  end

  it "initialises a workspace offline" do
    dir = new_repo
    expect_ok(rwm("init", dir: dir))
    expect(File).to exist(File.join(dir, "Gemfile.lock"))
  end
end
