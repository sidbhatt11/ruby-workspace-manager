# frozen_string_literal: true

require_relative "e2e_helper"
require "timeout"

# docs/conventions-and-hooks.md and docs/bootstrap.md: the hooks bootstrap
# installs, exercised through real git commits and pushes.
RSpec.describe "git hooks installed by bootstrap" do
  def workspace(name)
    dir = new_repo(name)
    yield dir if block_given?
    init_out = expect_ok(rwm("init", dir: dir)).out
    expect_ok(rwm("new", "lib", "core", dir: dir))
    expect_ok(rwm("new", "app", "web", dir: dir))
    # rwm init runs bootstrap too; together they are everything bootstrap said.
    @bootstrap_out = init_out + expect_ok(rwm("bootstrap", dir: dir)).out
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

    # A clean merge runs post-merge, not post-commit; one finished with
    # git commit after a conflict runs post-commit, for a merge commit.
    it "post-commit rebuilds the graph when a conflicted merge brings in a Gemfile change" do
      git("checkout", "--quiet", "-b", "side", dir: @dir)
      expect_ok(rwm("new", "lib", "extra", dir: @dir))
      gemfile = File.join(@dir, "libs", "core", "Gemfile")
      File.write(gemfile, File.read(gemfile).sub('# rwm_lib "some_dependency"', 'rwm_lib "extra"'))
      write(File.join(@dir, "NOTES.md"), "side\n")
      commit_all(@dir, "core uses extra")
      git("checkout", "--quiet", "main", dir: @dir)
      write(File.join(@dir, "NOTES.md"), "main\n")
      commit_all(@dir, "notes")
      expect_ok(rwm("graph", dir: @dir))
      expect(graph_edges(@dir)).not_to include("core")

      expect(E2E.run("git", "merge", "--quiet", "side", dir: @dir).success?).to be false # NOTES.md conflicts
      write(File.join(@dir, "NOTES.md"), "both\n")
      git("add", "NOTES.md", dir: @dir)
      git("commit", "--quiet", "--no-edit", dir: @dir)

      expect(graph_edges(@dir)).to include("core" => ["extra"])
    end

    it "pre-push blocks a push that breaks the conventions" do
      break_conventions(@dir)
      commit_all(@dir, "core depends on web")

      push = E2E.run("git", "push", "--quiet", "origin", "main", dir: @dir)

      expect(push.success?).to be(false), push.to_s
      expect(expect_exit(rwm("check", dir: @dir), 5).out + rwm("check", dir: @dir).err).to include("core")
    end
  end

  # docs/running-tasks.md: interrupting rwm outside a task run (#62), here
  # during the root's rake bootstrap, as a cancelled CI job would.
  describe "an interrupted bootstrap" do
    it "exits 130 on SIGTERM and leaves the root's bootstrap task not running" do
      dir = workspace("interrupted")
      pid_file = File.join(dir, "bootstrap.pid")
      File.write(File.join(dir, "Rakefile"), %(task(:bootstrap) { File.write(#{pid_file.inspect}, Process.pid.to_s); sleep 30 }\n))
      rwm_pid = Bundler.with_unbundled_env { Process.spawn(E2E.env, "rwm", "bootstrap", chdir: dir, out: File::NULL, err: File::NULL) }
      task_pid = nil
      begin
        Timeout.timeout(60) { sleep 0.1 until File.exist?(pid_file) && !File.read(pid_file).empty? }
        task_pid = File.read(pid_file).to_i

        Process.kill("TERM", rwm_pid)
        status = Timeout.timeout(15) { Process.wait2(rwm_pid).last }

        expect(status.exitstatus).to eq(130)
        Timeout.timeout(5) { sleep 0.05 while process_alive?(task_pid) }
      ensure
        [rwm_pid, task_pid].compact.each { |pid| Process.kill("KILL", pid) if process_alive?(pid) }
      end
    end

    def process_alive?(pid)
      Process.kill(0, pid)
      true
    rescue Errno::ESRCH
      false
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
      expect_ok(rwm("new", "lib", "old", dir: @dir))
    end

    def graph_packages(dir)
      JSON.parse(File.read(File.join(dir, ".rwm", "graph.json")))["packages"].keys
    end

    # Signing approves every unsigned hook of that kind, a teammate's too, so
    # rwm prints the commands and the user runs them, as here.
    it "adds its hooks, keeps the user's comments, and tells the user how to sign the change" do
      config = File.read(File.join(@dir, ".overcommit.yml"))
      expect(config).to include("# team settings: keep this comment", "PrePush:", "PostCommit:", "RwmCheck:", "RwmGraph:")

      commands = @bootstrap_out.lines.map(&:strip).select { |line| line.start_with?("bundle exec overcommit --sign") }
      expect(commands).to eq(["bundle exec overcommit --sign", "bundle exec overcommit --sign pre-push",
                              "bundle exec overcommit --sign post-commit"])
      commands.each { |command| E2E.run!(*command.split, dir: @dir) }
    end

    it "post-commit, through Overcommit, rebuilds the graph when a commit changes a Gemfile" do
      commit_all(@dir, "workspace")
      gemfile = File.join(@dir, "apps", "web", "Gemfile")
      File.write(gemfile, File.read(gemfile).sub('# rwm_lib "some_dependency"', 'rwm_lib "core"'))

      commit_all(@dir, "web uses core")

      expect(graph_edges(@dir)).to eq("web" => ["core"])
    end

    it "post-commit, through Overcommit, rebuilds the graph when a commit deletes a package" do
      expect(graph_packages(@dir)).to include("old")
      FileUtils.rm_rf(File.join(@dir, "libs", "old"))

      commit_all(@dir, "drop old")

      expect(graph_packages(@dir)).not_to include("old")
    end

    # overcommit --install approves the config; bootstrap must not run it again
    # and so approve a change the user has not reviewed.
    it "a later bootstrap does not approve a teammate's change to .overcommit.yml" do
      config = File.join(@dir, ".overcommit.yml")
      File.write(config, File.read(config).sub("  ALL:\n    enabled: false\n",
                                               "  ALL:\n    enabled: false\n  AuthorName:\n    enabled: true\n    command: [\"true\"]\n"))
      E2E.run!("env", "OVERCOMMIT_DISABLE=1", "git", "commit", "--quiet", "-am", "teammate's hook change", dir: @dir)

      expect_ok(rwm("bootstrap", dir: @dir))
      commit = E2E.run("git", "commit", "--quiet", "--allow-empty", "-m", "next", dir: @dir)

      expect(commit.success?).to be(false), commit.to_s
      expect(commit.out + commit.err).to include("Signature of configuration file has changed")
    ensure
      E2E.run("env", "OVERCOMMIT_DISABLE=1", "git", "reset", "--quiet", "--hard", "HEAD~1", dir: @dir)
      E2E.run!("bundle", "exec", "overcommit", "--sign", dir: @dir)
    end

    it "pre-push, through Overcommit, blocks a push that breaks the conventions" do
      bare_remote(@dir)
      expect(E2E.run("git", "push", "--quiet", "origin", "main", dir: @dir).success?).to be true

      break_conventions(@dir)
      commit_all(@dir, "core depends on web")
      push = E2E.run("git", "push", "--quiet", "origin", "main", dir: @dir)

      expect(push.success?).to be(false), push.to_s
    end
  end
end
