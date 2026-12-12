# frozen_string_literal: true

# End-to-end harness: builds the gem from this checkout, installs it into a
# throwaway gem home, and runs the installed `rwm` against real workspaces.
# `bundle install` resolves from e2e/packs through a local index that stands
# in for rubygems.org, so nothing reaches the network. Run with
#
#   bundle exec rspec e2e
#
# Set RWM_E2E_KEEP=1 to keep the scratch directory for inspection.

require "bundler"
require "fileutils"
require "open3"
require "rubygems/package"
require "tmpdir"
require "json"
require "zlib"
require_relative "packs/checksums"

module E2E
  ROOT = File.expand_path("..", __dir__)

  Result = Struct.new(:out, :err, :status) do
    def code = status.exitstatus
    def success? = status.success?
    def to_s = "exit #{code}\n--- stdout\n#{out}--- stderr\n#{err}"
  end

  class << self
    attr_reader :home

    def setup
      @home = File.realpath(Dir.mktmpdir("rwm-e2e-"))
      @gem_home = File.join(@home, "gems")
      @mirror = File.join(@home, "mirror")
      build_mirror
      install_rwm
    end

    def teardown
      return unless @home

      if ENV["RWM_E2E_KEEP"]
        warn "e2e: kept #{@home}"
      else
        FileUtils.rm_rf(@home)
      end
    end

    # Everything a command run by the suite sees: the throwaway gem home, the
    # mirror in place of rubygems.org, and no user git, Bundler or RubyGems
    # configuration (a global commit-signing setup must not reach test commits).
    def env
      # Bundler drops BUNDLE_* itself (with_unbundled_env); BUNDLER_* it keeps.
      inherited = ENV.keys.select { |key| key.start_with?("BUNDLER_") }.to_h { |key| [key, nil] }
      inherited.merge(
        "GEM_HOME" => @gem_home,
        "GEM_PATH" => @gem_home,
        "GEMRC" => File::NULL,
        "GEM_SPEC_CACHE" => File.join(@home, "spec-cache"),
        "PATH" => "#{File.join(@gem_home, "bin")}:#{ENV.fetch("PATH")}",
        "BUNDLE_MIRROR__HTTPS://RUBYGEMS__ORG/" => "file://#{@mirror}",
        "BUNDLE_USER_HOME" => File.join(@home, "bundle-home"),
        # A file:// source gives Bundler no checksums for gems that were already
        # installed (rubygems.org's compact index does), so Bundler 4 would write
        # empty CHECKSUMS entries that a frozen install then refuses.
        "BUNDLE_LOCKFILE_CHECKSUMS" => "false",
        "BUNDLE_GEMFILE" => nil,
        "BUNDLE_LOCKFILE" => nil,
        "RUBYOPT" => nil,
        "RUBYLIB" => nil,
        "GIT_CONFIG_GLOBAL" => File::NULL,
        "GIT_CONFIG_NOSYSTEM" => "1",
        "GIT_AUTHOR_NAME" => "E2E",
        "GIT_AUTHOR_EMAIL" => "e2e@example.invalid",
        "GIT_COMMITTER_NAME" => "E2E",
        "GIT_COMMITTER_EMAIL" => "e2e@example.invalid"
      )
    end

    def run(*cmd, dir:)
      out, err, status = Bundler.with_unbundled_env { Open3.capture3(env, *cmd, chdir: dir) }
      Result.new(out, err, status)
    end

    def run!(*cmd, dir:)
      result = run(*cmd, dir: dir)
      raise "#{cmd.join(" ")} failed in #{dir}\n#{result}" unless result.success?

      result
    end

    private

    # A static rubygems index (the full index Bundler reads from a file://
    # source) over the packs, once they match their lockfile's checksums.
    def build_mirror
      quick = File.join(@mirror, "quick", "Marshal.4.8")
      FileUtils.mkdir_p([File.join(@mirror, "gems"), quick])
      tuples = E2EPacks.verify!.map do |file, data|
        path = File.join(@mirror, "gems", file)
        File.binwrite(path, data)
        spec = Gem::Package.new(path).spec
        raise "#{file} holds #{spec.full_name}" unless "#{spec.full_name}.gem" == file

        File.binwrite(File.join(quick, "#{spec.full_name}.gemspec.rz"), Zlib::Deflate.deflate(Marshal.dump(spec)))
        [spec.name, spec.version, spec.platform.to_s]
      end
      released, prerelease = tuples.partition { |tuple| !tuple[1].prerelease? }
      latest = released.group_by { |name, _, platform| [name, platform] }.map { |_, list| list.max_by { |t| t[1] } }
      write_index("specs.4.8.gz", released)
      write_index("prerelease_specs.4.8.gz", prerelease)
      write_index("latest_specs.4.8.gz", latest)
    end

    def write_index(name, tuples)
      Zlib::GzipWriter.open(File.join(@mirror, name)) { |gz| gz.write(Marshal.dump(tuples)) }
    end

    def install_rwm
      gem_file = File.join(@home, "ruby_workspace_manager.gem")
      run!("gem", "build", "ruby_workspace_manager.gemspec", "--output", gem_file, dir: ROOT)
      run!("gem", "install", gem_file, "--no-document", "--clear-sources", "--source", "file://#{@mirror}/", dir: @home)
    end
  end

  module Helpers
    def rwm(*args, dir:) = E2E.run("rwm", *args, dir: dir)
    def git(*args, dir:) = E2E.run!("git", *args, dir: dir)

    # A fresh repository on branch main, as `git init` leaves it.
    def new_repo(name = "workspace")
      dir = File.join(E2E.home, "#{name}-#{SecureRandom.hex(4)}")
      FileUtils.mkdir_p(dir)
      git("init", "--quiet", "--initial-branch=main", dir: dir)
      dir
    end

    def write(path, content)
      FileUtils.mkdir_p(File.dirname(path))
      File.write(path, content)
    end

    def commit_all(dir, message)
      git("add", "-A", dir: dir)
      git("commit", "--quiet", "-m", message, dir: dir)
    end

    def expect_ok(result)
      expect(result.success?).to be(true), result.to_s
      result
    end

    def expect_exit(result, code)
      expect(result.code).to eq(code), result.to_s
      result
    end
  end
end

require "securerandom"

RSpec.configure do |config|
  config.include E2E::Helpers
  config.before(:suite) { E2E.setup }
  config.after(:suite) { E2E.teardown }
  config.order = :defined
end
