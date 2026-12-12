# frozen_string_literal: true

require "spec_helper"
require "open3"

# The CI setup documented in docs/affected-detection.md ("Affected detection in
# CI"), checked against a simulated actions/checkout: init, add the remote,
# fetch the pull request's commit at the configured depth, check it out
# detached. This simulates the action; it is not the action itself.
RSpec.describe "Affected detection with the documented CI setup" do
  def git(*args, dir:)
    out, err, status = Open3.capture3("git", "-c", "user.name=t", "-c", "user.email=t@example.com",
                                      "-c", "commit.gpgsign=false", *args, chdir: dir)
    raise "git #{args.join(' ')} failed: #{err}" unless status.success?

    out
  end

  # A workspace on main, plus a feature branch that changes one package.
  def origin_repo(dir)
    origin = File.join(dir, "origin")
    FileUtils.mkdir_p(origin)
    create_fixture_workspace(origin, packages: { auth: { type: :lib }, billing: { type: :lib } })
    git("add", "-A", dir: origin)
    git("commit", "-qm", "one", dir: origin)
    File.write(File.join(origin, "README.md"), "x\n")
    git("add", "-A", dir: origin)
    git("commit", "-qm", "two", dir: origin)
    git("checkout", "-qb", "feature", dir: origin)
    File.write(File.join(origin, "libs/auth/lib/auth.rb"), "module Auth; CHANGED = 1; end\n")
    git("commit", "-qam", "change auth", dir: origin)
    origin
  end

  # What actions/checkout does for a pull request; depth nil means fetch-depth: 0.
  def ci_checkout(origin, dir, depth:)
    checkout = File.join(dir, "checkout-#{depth || 'full'}")
    FileUtils.mkdir_p(checkout)
    git("init", "-q", dir: checkout)
    git("remote", "add", "origin", "file://#{origin}", dir: checkout)
    if depth
      git("fetch", "-q", "--no-tags", "--depth=#{depth}", "origin", "+refs/heads/feature:refs/remotes/origin/feature", dir: checkout)
    else
      git("fetch", "-q", "--no-tags", "origin", "+refs/heads/*:refs/remotes/origin/*", dir: checkout)
    end
    git("checkout", "-q", "--detach", "origin/feature", dir: checkout)
    checkout
  end

  def affected(checkout)
    workspace = Rwm::Workspace.find(checkout)
    graph = Rwm::DependencyGraph.build(workspace)
    Rwm::AffectedDetector.new(workspace, graph, committed_only: true, base_branch: "origin/main")
                         .affected_packages.map(&:name)
  end

  it "is the setup the guide documents" do
    guide = File.read(File.expand_path("../../docs/affected-detection.md", __dir__))

    expect(guide).to include("fetch-depth: 0")
    expect(guide).to include("rwm run spec --affected --committed --base origin/main")
  end

  it "reports exactly the changed package with fetch-depth: 0 and --base origin/main" do
    Dir.mktmpdir do |dir|
      dir = File.realpath(dir)
      checkout = ci_checkout(origin_repo(dir), dir, depth: nil)

      expect(affected(checkout)).to eq(["auth"])
    end
  end

  it "fails loudly on the default single-commit checkout and says to fetch full history" do
    Dir.mktmpdir do |dir|
      dir = File.realpath(dir)
      checkout = ci_checkout(origin_repo(dir), dir, depth: 1)
      git("fetch", "-q", "origin", "main", "--depth=1", dir: checkout)

      expect { affected(checkout) }.to raise_error(Rwm::InvalidBaseRefError, /fetch-depth: 0/)
    end
  end
end
