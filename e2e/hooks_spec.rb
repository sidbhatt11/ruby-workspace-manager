# frozen_string_literal: true

require_relative "e2e_helper"

# docs/conventions-and-hooks.md and docs/bootstrap.md: the hooks bootstrap
# installs, exercised through real git commits and pushes.
RSpec.describe "git hooks installed by bootstrap" do
  def workspace(name)
    dir = new_repo(name)
    yield dir if block_given?
    expect_ok(rwm("init", dir: dir))
    expect_ok(rwm("new", "lib", "core", dir: dir))
    expect_ok(rwm("new", "app", "web", dir: dir))
    expect_ok(rwm("bootstrap", dir: dir))
    dir
  end

  def bare_remote(dir)
    remote = File.join(E2E.home, "remote-#{SecureRandom.hex(4)}.git")
    git("init", "--quiet", "--bare", remote, dir: E2E.home)
    git("remote", "add", "origin", remote, dir: dir)
  end

  # A library depending on an application breaks the first convention.
  def break_conventions(dir)
    gemfile = File.join(dir, "libs", "core", "Gemfile")
    File.write(gemfile, File.read(gemfile) + %(gem "web", path: "../../apps/web"\n))
  end

  def graph_edges(dir)
    JSON.parse(File.read(File.join(dir, ".rwm", "graph.json")))["edges"].reject { |_, deps| deps.empty? }
  end

  describe "without Overcommit" do
    before(:all) do
      @dir = workspace("plain-hooks") do |dir|
        write(File.join(dir, ".git", "hooks", "pre-push"), "#!/bin/sh\necho existing-pre-push-hook\n")
        File.chmod(0o755, File.join(dir, ".git", "hooks", "pre-push"))
      end
      commit_all(@dir, "workspace")
      bare_remote(@dir)
    end

    it "adds to an existing hook instead of replacing it" do
      hook = File.read(File.join(@dir, ".git", "hooks", "pre-push"))

      expect(hook).to include("echo existing-pre-push-hook", "bundle exec rwm check")
    end

    it "lets a push through when the conventions hold" do
      push = E2E.run("git", "push", "--quiet", "origin", "main", dir: @dir)

      expect(push.success?).to be(true), push.to_s
    end

    it "post-commit rebuilds the graph when a commit changes a Gemfile" do
      gemfile = File.join(@dir, "apps", "web", "Gemfile")
      File.write(gemfile, File.read(gemfile).sub('# rwm_lib "some_dependency"', 'rwm_lib "core"'))
      expect(graph_edges(@dir)).to eq({})

      commit_all(@dir, "web uses core")

      expect(graph_edges(@dir)).to eq("web" => ["core"])
    end

    it "pre-push blocks a push that breaks the conventions" do
      break_conventions(@dir)
      commit_all(@dir, "core depends on web")

      push = E2E.run("git", "push", "--quiet", "origin", "main", dir: @dir)

      expect(push.success?).to be(false), push.to_s
      expect(expect_exit(rwm("check", dir: @dir), 5).out + rwm("check", dir: @dir).err).to include("core")
    end
  end

  describe "with Overcommit" do
    before(:all) do
      @dir = workspace("overcommit-hooks") do |dir|
        write(File.join(dir, "Gemfile"), <<~RUBY)
          source "https://rubygems.org"

          gem "overcommit"
          gem "rake"
          gem "ruby_workspace_manager"
        RUBY
        write(File.join(dir, ".overcommit.yml"), "# team settings: keep this comment\nPreCommit:\n  ALL:\n    enabled: false\n")
      end
    end

    it "enables rwm's scripts in .overcommit.yml and keeps the user's comments" do
      config = File.read(File.join(@dir, ".overcommit.yml"))

      expect(config).to include("# team settings: keep this comment", "PrePush:", "PostCommit:", "CustomScript:")
      %w[pre_push/rwm_check post_commit/rwm_graph].each do |script|
        expect(File.executable?(File.join(@dir, ".git-hooks", script))).to be(true), script
      end
    end

    it "post-commit, through Overcommit, rebuilds the graph when a commit changes a Gemfile" do
      pending "#58: the CustomScript entries rwm writes have no command, so Overcommit never runs them"
      commit_all(@dir, "workspace")
      gemfile = File.join(@dir, "apps", "web", "Gemfile")
      File.write(gemfile, File.read(gemfile).sub('# rwm_lib "some_dependency"', 'rwm_lib "core"'))

      commit_all(@dir, "web uses core")

      expect(graph_edges(@dir)).to eq("web" => ["core"])
    end

    it "pre-push, through Overcommit, blocks a push that breaks the conventions" do
      pending "#58: the CustomScript entries rwm writes have no command, so Overcommit never runs them"
      bare_remote(@dir)
      expect(E2E.run("git", "push", "--quiet", "origin", "main", dir: @dir).success?).to be true

      break_conventions(@dir)
      commit_all(@dir, "core depends on web")
      push = E2E.run("git", "push", "--quiet", "origin", "main", dir: @dir)

      expect(push.success?).to be(false), push.to_s
    end
  end
end
