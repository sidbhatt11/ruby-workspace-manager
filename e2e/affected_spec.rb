# frozen_string_literal: true

require_relative "e2e_helper"

# docs/affected-detection.md and the CI recipe in docs/running-tasks.md, on a
# real repository and a real CI-style clone of it. Expected sets are worked
# out by hand from this graph:
#
#   core <- auth <- web      billing (alone)
RSpec.describe "affected detection, locally and in the documented CI setup" do
  before(:all) do
    @dir = new_repo
    expect_ok(rwm("init", dir: @dir))
    %w[core auth billing].each { |name| expect_ok(rwm("new", "lib", name, dir: @dir)) }
    expect_ok(rwm("new", "app", "web", dir: @dir))
    { "libs/auth/Gemfile" => "core", "apps/web/Gemfile" => "auth" }.each do |gemfile, lib|
      file = File.join(@dir, gemfile)
      File.write(file, File.read(file).sub('# rwm_lib "some_dependency"', %(rwm_lib "#{lib}")))
    end
    %w[libs/core libs/auth libs/billing apps/web].each do |pkg|
      name = File.basename(pkg)
      write(File.join(@dir, pkg, "spec", "#{name}_spec.rb"), %(RSpec.describe("#{name}") { it("passes") { expect(1).to eq(1) } }\n))
    end
    expect_ok(rwm("bootstrap", dir: @dir))
    commit_all(@dir, "workspace")
    git("checkout", "--quiet", "-b", "feature", dir: @dir)
  end

  def dir = @dir
  def path(*parts) = File.join(@dir, *parts)

  def affected(*args, in_dir: dir)
    result = expect_ok(rwm("affected", *args, dir: in_dir))
    result.out.lines.filter_map do |line|
      name, marker = line.strip.split(" ")
      [name, marker] if marker == "(changed)" || marker == "(dependent)"
    end.to_h
  end

  # Undo every change since the branch point, committed or not.
  def reset_feature
    git("reset", "--quiet", "--hard", "main", dir: dir)
    git("clean", "--quiet", "-fd", dir: dir)
  end

  after { reset_feature }

  it "finds nothing on a branch with no changes" do
    expect(expect_ok(rwm("affected", dir: dir)).out).to eq("No packages affected.\n")
  end

  it "a committed change affects the package and everything that depends on it" do
    write(path("libs", "auth", "lib", "auth", "token.rb"), "# token\n")
    commit_all(dir, "auth change")

    expect(affected).to eq("auth" => "(changed)", "web" => "(dependent)")
  end

  it "counts staged, unstaged and untracked changes, and --committed ignores them" do
    File.write(path("libs", "core", "lib", "core.rb"), "module Core\nend\n# unstaged\n")
    write(path("libs", "billing", "lib", "billing", "new.rb"), "# untracked\n")

    expect(affected).to eq("core" => "(changed)", "billing" => "(changed)", "auth" => "(dependent)", "web" => "(dependent)")
    expect(expect_ok(rwm("affected", "--committed", dir: dir)).out).to eq("No packages affected.\n")

    git("add", "libs/core/lib/core.rb", dir: dir)
    expect(affected.keys).to contain_exactly("core", "billing", "auth", "web")
  end

  it "ignores inert root files and treats any other root change as affecting everything" do
    write(path("NOTES.md"), "notes\n")
    write(path("docs", "guide.md"), "guide\n")
    write(path(".github", "workflows", "ci.yml"), "name: CI\n")
    expect(expect_ok(rwm("affected", dir: dir)).out).to eq("No packages affected.\n")

    File.write(path("Rakefile"), File.read(path("Rakefile")) + "# root change\n")
    expect(affected.keys).to contain_exactly("core", "auth", "billing", "web")
  end

  it "reads extra ignore patterns from .rwm/affected_ignore" do
    write(path("scratch.txt"), "scratch\n")
    expect(affected.keys).to contain_exactly("core", "auth", "billing", "web")

    write(path(".rwm", "affected_ignore"), "# local scratch files\nscratch.txt\n")
    expect(expect_ok(rwm("affected", dir: dir)).out).to eq("No packages affected.\n")
  ensure
    FileUtils.rm_f(path(".rwm", "affected_ignore"))
  end

  it "rwm spec --affected runs only the affected packages" do
    write(path("libs", "auth", "lib", "auth", "token.rb"), "# token\n")
    commit_all(dir, "auth change")

    result = expect_ok(rwm("spec", "--affected", "--no-cache", dir: dir))

    expect(result.out).to include("[auth] 1 example, 0 failures", "[web] 1 example, 0 failures")
    expect(result.out).not_to include("[core] 1 example", "[billing] 1 example")
  end

  it "a base ref that does not exist exits 6 instead of reporting nothing" do
    expect_exit(rwm("affected", "--base", "nosuch", dir: dir), 6)
  end

  describe "in a CI checkout (docs/affected-detection.md, 'Affected detection in CI')" do
    # What actions/checkout does with fetch-depth: 0: fetch every branch as
    # origin/*, then check out the commit detached. There is no local main.
    def ci_checkout(branch, depth: nil)
      ci = File.join(E2E.home, "ci-#{SecureRandom.hex(4)}")
      FileUtils.mkdir_p(ci)
      git("init", "--quiet", dir: ci)
      git("remote", "add", "origin", "file://#{dir}", dir: ci)
      depth_args = depth ? ["--depth=#{depth}"] : []
      git("fetch", "--quiet", *depth_args, "origin", "+refs/heads/*:refs/remotes/origin/*", dir: ci)
      git("checkout", "--quiet", "--detach", "origin/#{branch}", dir: ci)
      ci
    end

    before do
      write(path("libs", "auth", "lib", "auth", "token.rb"), "# token\n")
      commit_all(dir, "auth change")
    end

    it "the documented command runs exactly the affected packages" do
      ci = ci_checkout("feature")
      expect_ok(rwm("bootstrap", dir: ci))

      result = expect_ok(rwm("run", "spec", "--affected", "--committed", "--base", "origin/main", dir: ci))

      expect(result.out).to include("[auth] 1 example, 0 failures", "[web] 1 example, 0 failures")
      expect(result.out).not_to include("[core] 1 example", "[billing] 1 example")
    end

    it "bootstrapping the checkout leaves committed lockfiles unchanged" do
      pending "#57: rwm_lib writes absolute paths into Gemfile.lock"
      ci = ci_checkout("feature")
      expect_ok(rwm("bootstrap", dir: ci))

      expect(E2E.run("git", "status", "--porcelain", dir: ci).out).to eq("")
    end

    it "a frozen bundle install works in the checkout" do
      pending "#57: rwm_lib writes absolute paths into Gemfile.lock"
      ci = ci_checkout("feature")

      expect_ok(E2E.run("env", "BUNDLE_FROZEN=true", "bundle", "install", dir: File.join(ci, "apps", "web")))
    end

    it "without --base there is no local main, and the error names origin/main" do
      ci = ci_checkout("feature")

      result = expect_exit(rwm("affected", "--committed", dir: ci), 6)

      expect(result.err).to include("Base ref 'main' does not exist, but 'origin/main' does")
    end

    it "a shallow fetch has no merge base, and the error says to fetch full history" do
      ci = ci_checkout("feature", depth: 1)

      result = expect_exit(rwm("affected", "--committed", "--base", "origin/main", dir: ci), 6)

      expect(result.err).to include("no merge base", "fetch-depth: 0")
    end

    it "on the base branch itself, --affected finds nothing to run" do
      ci = ci_checkout("main")

      expect(expect_ok(rwm("affected", "--committed", "--base", "origin/main", dir: ci)).out).to eq("No packages affected.\n")
    end
  end
end
