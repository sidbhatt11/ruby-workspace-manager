# frozen_string_literal: true

require "spec_helper"
require "open3"
require "rbconfig"

# Exit codes are a compatibility contract from 1.0 (#23). Each case runs the
# real bin/rwm and checks the documented code.
RSpec.describe "rwm exit codes" do
  def rwm(*args, dir:)
    _, err, status = run_bin_rwm(*args, dir: dir)
    [status.exitstatus, err]
  end

  # On a wrong code the failure shows what rwm printed, so CI logs say why.
  def expect_exit(expected, *args, dir:)
    code, err = rwm(*args, dir: dir)
    expect(code).to eq(expected), "rwm #{args.join(" ")} exited #{code}, expected #{expected}. stderr:\n#{err}"
  end

  def workspace(dir, packages)
    create_fixture_workspace(dir, packages: packages)
    dir
  end

  ping = { rakefile_content: "task :ping do\n  puts 'pong'\nend\n" }

  it "is 0 on success" do
    Dir.mktmpdir do |dir|
      expect_exit(0, "list", dir: workspace(dir, auth: { type: :lib }))
    end
  end

  it "is 1 when a task fails" do
    Dir.mktmpdir do |dir|
      ws = workspace(dir, auth: { type: :lib, rakefile_content: "task :ping do\n  exit 1\nend\n" })
      expect_exit(1, "ping", "--no-cache", dir: ws)
    end
  end

  it "is 2 for a usage error" do
    Dir.mktmpdir do |dir|
      ws = workspace(dir, auth: { type: :lib })
      expect_exit(2, "run", dir: ws)
      expect_exit(2, "run", "ping", "--concurrency", "0", dir: ws)
      expect_exit(2, "run", "ping", "--no-such-flag", dir: ws)
      expect_exit(2, "info", dir: ws)
      expect_exit(2, "new", "widget", "x", dir: ws)
      expect_exit(2, "cache", dir: ws)
    end
  end

  it "is 3 for a dependency cycle" do
    Dir.mktmpdir do |dir|
      ws = workspace(dir, a: ping.merge(type: :lib, deps: [:b]), b: ping.merge(type: :lib, deps: [:a]))
      expect_exit(3, "ping", "--no-cache", dir: ws)
    end
  end

  it "is 4 when a named package does not exist" do
    Dir.mktmpdir do |dir|
      expect_exit(4, "info", "nope", dir: workspace(dir, auth: { type: :lib }))
    end
  end

  it "is 5 for a convention violation" do
    Dir.mktmpdir do |dir|
      ws = workspace(dir, api: { type: :app }, web: { type: :app, deps: [:api] })
      expect_exit(5, "check", dir: ws)
    end
  end

  it "is 6 for a base ref that cannot be used" do
    Dir.mktmpdir do |dir|
      expect_exit(6, "affected", "--base", "nope", dir: workspace(dir, auth: { type: :lib }))
    end
  end

  it "is 7 when no package defines the task" do
    Dir.mktmpdir do |dir|
      expect_exit(7, "specc", "--no-cache", dir: workspace(dir, auth: { type: :lib }))
    end
  end

  it "reports an unexpected error cleanly from a command that loads no option parser" do
    Dir.mktmpdir do |dir|
      ws = workspace(dir, auth: { type: :lib })
      libs = File.join(ws, "libs")
      File.chmod(0o000, libs)
      begin
        code, err = rwm("list", dir: ws)
      ensure
        File.chmod(0o755, libs)
      end

      expect(code).to eq(1)
      expect(err).to start_with("Error:")
      expect(err).not_to include("NameError")
    end
  end

  it "matches the table in the command reference" do
    reference = File.read(File.expand_path("../../docs/command-reference.md", __dir__))
    codes = {
      Rwm::Error => 1, Rwm::UsageError => 2, Rwm::CycleError => 3, Rwm::PackageNotFoundError => 4,
      Rwm::ConventionError => 5, Rwm::InvalidBaseRefError => 6, Rwm::TaskNotDefinedError => 7
    }

    codes.each do |klass, code|
      expect(klass::EXIT_CODE).to eq(code)
      expect(reference).to include("| `#{code}` |")
    end
    expect(reference).to include("| `130` |")
  end
end
