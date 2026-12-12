# frozen_string_literal: true

require "spec_helper"
require "rwm/gemfile"

RSpec.describe Rwm::GemfileDsl do
  let(:dsl) { Bundler::Dsl.new }

  # rwm_lib passes a path relative to the Gemfile being evaluated, so the
  # lockfile records the same path in every checkout (#57). A Dsl that has
  # evaluated no Gemfile resolves against Bundler's root, as Bundler does.
  def resolving_to(dir)
    satisfy("a relative path resolving to #{dir}") do |path|
      Pathname.new(path).relative? &&
        File.realpath(File.expand_path(path, File.realpath(Bundler.root))) == File.realpath(dir)
    end
  end

  describe "#rwm_workspace_root" do
    it "returns the git root directory" do
      root = dsl.rwm_workspace_root
      expect(root).to be_a(String)
      expect(root).not_to be_empty
      # .git is a file, not a directory, in a linked worktree or a submodule.
      expect(File.exist?(File.join(root, ".git"))).to be true
      expect(root).to eq(`git rev-parse --show-toplevel`.strip)
    end

    it "reads a non-ASCII root as UTF-8 when the locale encoding is US-ASCII (LC_ALL=C)" do
      saved_root = Rwm.workspace_root
      Dir.mktmpdir do |tmp|
        dir = File.join(tmp, "dépôt")
        FileUtils.mkdir_p(dir)
        system("git", "init", "--quiet", dir)

        root = Dir.chdir(dir) { with_c_locale_encoding { Bundler::Dsl.new.rwm_workspace_root } }

        expect(root).to eq(File.realpath(dir))
        expect(root.encoding).to eq(Encoding::UTF_8)
      end
    ensure
      Rwm.workspace_root = saved_root
    end

    it "raises when not inside a git repository" do
      fresh_dsl = Bundler::Dsl.new
      allow(Open3).to receive(:capture3).with("git", "-C", Dir.pwd, "rev-parse", "--show-toplevel")
        .and_return(["", "", instance_double(Process::Status, success?: false)])

      expect { fresh_dsl.rwm_workspace_root }.to raise_error(RuntimeError, /not inside a git repository/)
    end
  end

  describe "a Gemfile evaluated from outside its repository (#48)" do
    around do |example|
      saved_root = Rwm.workspace_root
      Rwm.workspace_root = nil
      Dir.mktmpdir do |tmp|
        @workspace = File.join(tmp, "workspace")
        FileUtils.mkdir_p(File.join(@workspace, "libs", "core"))
        FileUtils.mkdir_p(File.join(@workspace, "apps", "web"))
        system("git", "init", "--quiet", @workspace)
        @gemfile = File.join(@workspace, "apps", "web", "Gemfile")
        File.write(@gemfile, "rwm_lib \"core\"\n")
        @elsewhere = File.join(tmp, "elsewhere")
        FileUtils.mkdir_p(@elsewhere)
        example.run
      end
    ensure
      Rwm.workspace_root = saved_root
    end

    # Where core resolves to, from the evaluated Gemfile's directory; the path
    # itself must be relative.
    def core_path_from(dir)
      gemfile_dsl = Bundler::Dsl.new
      Dir.chdir(dir) { gemfile_dsl.eval_gemfile(@gemfile) }
      source = gemfile_dsl.dependencies.find { |dep| dep.name == "core" }.source
      expect(source.path).to be_relative
      File.realpath(File.expand_path(source.path.to_s, source.root_path.to_s))
    end

    it "records a path relative to the Gemfile, the same in every checkout (#57)" do
      lib_gemfile = File.join(@workspace, "libs", "auth", "Gemfile")
      FileUtils.mkdir_p(File.dirname(lib_gemfile))
      File.write(lib_gemfile, "rwm_lib \"core\"\n")
      paths = [@gemfile, lib_gemfile].map do |gemfile|
        gemfile_dsl = Bundler::Dsl.new
        Dir.chdir(@elsewhere) { gemfile_dsl.eval_gemfile(gemfile) }
        gemfile_dsl.dependencies.find { |dep| dep.name == "core" }.source.path.to_s
      end

      expect(paths).to eq(["../../libs/core", "../core"])
    end

    it "still finds the library when the Gemfile is reached through a symlink at another depth" do
      link_parent = File.join(@elsewhere, "x", "y")
      FileUtils.mkdir_p(link_parent)
      File.symlink(File.join(@workspace, "apps", "web"), File.join(link_parent, "link"))
      FileUtils.mkdir_p(File.join(@elsewhere, "x", "libs", "core")) # where a wrong ../../libs/core would land
      gemfile_dsl = Bundler::Dsl.new
      Dir.chdir(@elsewhere) { gemfile_dsl.eval_gemfile(File.join(link_parent, "link", "Gemfile")) }
      source = gemfile_dsl.dependencies.find { |dep| dep.name == "core" }.source

      expect(File.realpath(File.expand_path(source.path.to_s, source.root_path.to_s)))
        .to eq(File.join(File.realpath(@workspace), "libs", "core"))
    end

    it "follows a library's dependency declared in a file it pulls in from another directory" do
      FileUtils.mkdir_p(File.join(@workspace, "libs", "auth"))
      File.write(File.join(@workspace, "shared.rb"), %(rwm_lib "core"\n))
      File.write(File.join(@workspace, "libs", "auth", "Gemfile"), %(eval_gemfile "../../shared.rb"\n))
      File.write(@gemfile, %(rwm_lib "auth"\n))
      gemfile_dsl = Bundler::Dsl.new
      Dir.chdir(@elsewhere) { gemfile_dsl.eval_gemfile(@gemfile) }

      expect(gemfile_dsl.dependencies.map(&:name)).to contain_exactly("auth", "core")
    end

    it "resolves libs/ against the Gemfile's repository when run outside any repository" do
      expect(core_path_from(@elsewhere)).to eq(File.join(File.realpath(@workspace), "libs", "core"))
    end

    it "resolves from the Gemfile when the first rwm_lib call is in a helper file outside the repository" do
      helper = File.join(@elsewhere, "helpers.rb")
      File.write(helper, %(module RwmSpecHelpers; def common_libs = rwm_lib("core"); end\n))
      load helper
      Bundler::Dsl.include(RwmSpecHelpers)
      File.write(@gemfile, "common_libs\n")

      expect(core_path_from(@elsewhere)).to eq(File.join(File.realpath(@workspace), "libs", "core"))
    end

    it "resolves from the top-level Gemfile when a Gemfile it pulls in from another repository calls rwm_lib first" do
      system("git", "init", "--quiet", @elsewhere)
      FileUtils.mkdir_p(File.join(@elsewhere, "libs", "core"))
      shared = File.join(@elsewhere, "Gemfile.shared")
      File.write(shared, %(rwm_lib "core"\n))
      File.write(@gemfile, "eval_gemfile #{shared.inspect}\n")

      expect(core_path_from(@elsewhere)).to eq(File.join(File.realpath(@workspace), "libs", "core"))
    end

    it "resolves from the Gemfile path when the contents are passed in and no file exists there" do
      virtual = File.join(@workspace, "apps", "web", "Gemfile.virtual")
      gemfile_dsl = Bundler::Dsl.new
      Dir.chdir(@elsewhere) { gemfile_dsl.eval_gemfile(virtual, %(rwm_lib "core"\n)) }

      source = gemfile_dsl.dependencies.find { |dep| dep.name == "core" }.source
      expect(source.path).to be_relative
      expect(File.realpath(File.expand_path(source.path.to_s, source.root_path.to_s)))
        .to eq(File.join(File.realpath(@workspace), "libs", "core"))
    end

    it "resolves libs/ against the Gemfile's repository when run inside a different one" do
      system("git", "init", "--quiet", @elsewhere)

      expect(core_path_from(@elsewhere)).to eq(File.join(File.realpath(@workspace), "libs", "core"))
    end
  end

  describe "#rwm_lib" do
    let(:tmpdir) { Dir.mktmpdir("rwm-gemfile-dsl") }
    let(:root) { tmpdir }

    before do
      allow(dsl).to receive(:rwm_workspace_root).and_return(root)
      allow(dsl).to receive(:gem)
      FileUtils.mkdir_p(File.join(root, "libs", "auth"))
    end

    after { FileUtils.rm_rf(tmpdir) }

    it "calls gem with the correct path under libs/" do
      expected_path = File.join(root, "libs", "auth")

      dsl.rwm_lib("auth")
      expect(dsl).to have_received(:gem).with("auth", path: resolving_to(expected_path))
    end

    it "accepts string or symbol names" do
      expected_path = File.join(root, "libs", "auth")

      dsl.rwm_lib(:auth)
      expect(dsl).to have_received(:gem).with("auth", path: resolving_to(expected_path))
    end

    it "raises when the library directory does not exist" do
      expect { dsl.rwm_lib("nonexistent") }.to raise_error(
        RuntimeError, /rwm_lib 'nonexistent': no library found at libs\/nonexistent/
      )
    end

    it "passes extra options through to gem" do
      expected_path = File.join(root, "libs", "auth")

      dsl.rwm_lib("auth", group: :development)
      expect(dsl).to have_received(:gem).with("auth", group: :development, path: resolving_to(expected_path))
    end
  end

  describe "transitive resolution" do
    let(:tmpdir) { Dir.mktmpdir("rwm-gemfile-dsl") }
    let(:root) { tmpdir }

    before do
      allow(dsl).to receive(:rwm_workspace_root).and_return(root)
      allow(dsl).to receive(:gem)
    end

    after do
      FileUtils.rm_rf(tmpdir)
      Rwm.resolved_libs.clear
    end

    def write_lib_gemfile(name, content)
      lib_dir = File.join(root, "libs", name)
      FileUtils.mkdir_p(lib_dir)
      File.write(File.join(lib_dir, "Gemfile"), content)
    end

    it "adds transitive deps from target Gemfile" do
      write_lib_gemfile("core", <<~GEMFILE)
        source "https://rubygems.org"
      GEMFILE

      write_lib_gemfile("auth", <<~GEMFILE)
        source "https://rubygems.org"
        gem "core", path: "../../libs/core"
      GEMFILE

      dsl.rwm_lib("auth")

      expect(dsl).to have_received(:gem).with("auth", path: resolving_to(File.join(root, "libs", "auth")))
      expect(dsl).to have_received(:gem).with("core", path: resolving_to(File.join(root, "libs", "core")))
    end

    it "handles diamond deps without duplicates" do
      write_lib_gemfile("core", <<~GEMFILE)
        source "https://rubygems.org"
      GEMFILE

      write_lib_gemfile("auth", <<~GEMFILE)
        source "https://rubygems.org"
        gem "core", path: "../../libs/core"
      GEMFILE

      write_lib_gemfile("billing", <<~GEMFILE)
        source "https://rubygems.org"
        gem "core", path: "../../libs/core"
      GEMFILE

      dsl.rwm_lib("auth")
      dsl.rwm_lib("billing")

      expect(dsl).to have_received(:gem).with("core", path: resolving_to(File.join(root, "libs", "core"))).once
    end

    it "does not resolve same lib twice" do
      write_lib_gemfile("auth", <<~GEMFILE)
        source "https://rubygems.org"
      GEMFILE

      dsl.rwm_lib("auth")
      dsl.rwm_lib("auth")

      expect(dsl).to have_received(:gem).with("auth", path: resolving_to(File.join(root, "libs", "auth"))).once
    end

    it "skips commented-out rwm_lib lines in target Gemfile" do
      write_lib_gemfile("core", <<~GEMFILE)
        source "https://rubygems.org"
      GEMFILE

      write_lib_gemfile("auth", <<~GEMFILE)
        source "https://rubygems.org"
        # gem "core", path: "../../libs/core"
      GEMFILE

      dsl.rwm_lib("auth")

      expect(dsl).to have_received(:gem).with("auth", path: resolving_to(File.join(root, "libs", "auth")))
      expect(dsl).not_to have_received(:gem).with("core", anything)
    end

    it "resolves deep chains (A -> B -> C)" do
      write_lib_gemfile("base", <<~GEMFILE)
        source "https://rubygems.org"
      GEMFILE

      write_lib_gemfile("middle", <<~GEMFILE)
        source "https://rubygems.org"
        gem "base", path: "../../libs/base"
      GEMFILE

      write_lib_gemfile("top", <<~GEMFILE)
        source "https://rubygems.org"
        gem "middle", path: "../../libs/middle"
      GEMFILE

      dsl.rwm_lib("top")

      expect(dsl).to have_received(:gem).with("top", path: resolving_to(File.join(root, "libs", "top")))
      expect(dsl).to have_received(:gem).with("middle", path: resolving_to(File.join(root, "libs", "middle")))
      expect(dsl).to have_received(:gem).with("base", path: resolving_to(File.join(root, "libs", "base")))
    end

    it "handles cycles without infinite recursion" do
      write_lib_gemfile("alpha", <<~GEMFILE)
        source "https://rubygems.org"
        gem "beta", path: "../../libs/beta"
      GEMFILE

      write_lib_gemfile("beta", <<~GEMFILE)
        source "https://rubygems.org"
        gem "alpha", path: "../../libs/alpha"
      GEMFILE

      expect { dsl.rwm_lib("alpha") }.not_to raise_error

      expect(dsl).to have_received(:gem).with("alpha", path: resolving_to(File.join(root, "libs", "alpha"))).once
      expect(dsl).to have_received(:gem).with("beta", path: resolving_to(File.join(root, "libs", "beta"))).once
    end

    it "does not forward opts to transitive deps" do
      write_lib_gemfile("core", <<~GEMFILE)
        source "https://rubygems.org"
      GEMFILE

      write_lib_gemfile("auth", <<~GEMFILE)
        source "https://rubygems.org"
        gem "core", path: "../../libs/core"
      GEMFILE

      dsl.rwm_lib("auth", group: :development)

      expect(dsl).to have_received(:gem).with("auth", group: :development, path: resolving_to(File.join(root, "libs", "auth")))
      expect(dsl).to have_received(:gem).with("core", path: resolving_to(File.join(root, "libs", "core")))
    end

    it "ignores non-workspace path deps in target Gemfile" do
      write_lib_gemfile("auth", <<~GEMFILE)
        source "https://rubygems.org"
        gem "some_external", path: "/opt/external/some_external"
      GEMFILE

      dsl.rwm_lib("auth")

      expect(dsl).to have_received(:gem).with("auth", path: resolving_to(File.join(root, "libs", "auth")))
      expect(dsl).not_to have_received(:gem).with("some_external", anything)
    end

    it "does not leak sandbox libs into Rwm.resolved_libs" do
      write_lib_gemfile("core", <<~GEMFILE)
        source "https://rubygems.org"
      GEMFILE

      write_lib_gemfile("auth", <<~GEMFILE)
        source "https://rubygems.org"
        gem "core", path: "../../libs/core"
      GEMFILE

      dsl.rwm_lib("auth")

      # Each lib should appear exactly once — the sandbox scan should not
      # have added duplicates to the global set
      expect(Rwm.resolved_libs.to_a.sort).to eq(%w[auth core])
      expect(Rwm.resolved_libs.size).to eq(2)
    end

    it "populates Rwm.resolved_libs with all resolved names" do
      write_lib_gemfile("core", <<~GEMFILE)
        source "https://rubygems.org"
      GEMFILE

      write_lib_gemfile("auth", <<~GEMFILE)
        source "https://rubygems.org"
        gem "core", path: "../../libs/core"
      GEMFILE

      dsl.rwm_lib("auth")

      expect(Rwm.resolved_libs).to contain_exactly("auth", "core")
    end
  end

  describe "Rwm.workspace_root caching" do
    before { Rwm.workspace_root = nil }
    after  { Rwm.workspace_root = nil }

    it "caches workspace root at the module level during rwm_workspace_root" do
      root = dsl.rwm_workspace_root
      expect(Rwm.workspace_root).to eq(root)
    end

    it "does not overwrite an existing module-level value" do
      Rwm.workspace_root = "/already/set"
      dsl.rwm_workspace_root
      expect(Rwm.workspace_root).to eq("/already/set")
    end
  end

  describe "Rwm.lib_path" do
    before { Rwm.workspace_root = "/workspace" }
    after  { Rwm.workspace_root = nil }

    it "returns the lib directory for a given library name" do
      expect(Rwm.lib_path("auth")).to eq("/workspace/libs/auth/lib")
    end

    it "accepts symbols" do
      expect(Rwm.lib_path(:auth)).to eq("/workspace/libs/auth/lib")
    end

    it "raises when workspace root is not set" do
      Rwm.workspace_root = nil
      expect { Rwm.lib_path("auth") }.to raise_error(RuntimeError, /workspace root not set/)
    end
  end

end
