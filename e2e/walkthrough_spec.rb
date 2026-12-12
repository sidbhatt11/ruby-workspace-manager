# frozen_string_literal: true

require_relative "e2e_helper"

# The path a new user takes: README "Quick start", docs/getting-started.md and
# docs/running-tasks.md, step by step, with every answer worked out by hand
# from the workspace built here:
#
#   core            lib, rspec
#   auth  -> core   lib, rspec
#   web   -> auth   app, rspec; gets core only through auth (transitive)
#   billing         lib, minitest, depends on nothing
RSpec.describe "a new workspace, from rwm init to cached task runs" do
  before(:all) do
    @dir = new_repo
  end

  def dir = @dir
  def path(*parts) = File.join(@dir, *parts)

  def use_lib(package_gemfile, lib)
    gemfile = path(package_gemfile)
    File.write(gemfile, File.read(gemfile).sub('# rwm_lib "some_dependency"', %(rwm_lib "#{lib}")))
  end

  it "rwm init creates the workspace and bootstraps it" do
    result = expect_ok(rwm("init", dir: dir))

    expect(result.out).to include("Bootstrap complete!")
    expect(File.directory?(path("libs"))).to be true
    expect(File.directory?(path("apps"))).to be true
    expect(File.read(path("Gemfile"))).to include(%(gem "rake"), %(gem "ruby_workspace_manager"))
    expect(File.read(path("Rakefile"))).to include("task :bootstrap")
    expect(File.read(path(".gitignore")).lines.map(&:strip)).to include(".rwm/")
    expect(File).to exist(path("Gemfile.lock"))
    expect(File).to exist(path(".rwm", "graph.json"))
  end

  it "rwm init is idempotent" do
    before = %w[Gemfile Rakefile .gitignore].to_h { |f| [f, File.read(path(f))] }

    result = expect_ok(rwm("init", dir: dir))

    expect(result.out).not_to include("Created")
    expect(%w[Gemfile Rakefile .gitignore].to_h { |f| [f, File.read(path(f))] }).to eq(before)
  end

  it "rwm new scaffolds libraries and applications" do
    expect_ok(rwm("new", "lib", "core", dir: dir))
    expect_ok(rwm("new", "lib", "auth", dir: dir))
    expect_ok(rwm("new", "lib", "billing", "--test=minitest", dir: dir))
    expect_ok(rwm("new", "app", "web", dir: dir))

    expect(%w[Gemfile core.gemspec Rakefile lib/core.rb spec/spec_helper.rb].map { |f| File.exist?(path("libs", "core", f)) })
      .to all(be true)
    expect(%w[Gemfile web.gemspec Rakefile app/web.rb spec/spec_helper.rb].map { |f| File.exist?(path("apps", "web", f)) })
      .to all(be true)
    expect(File).to exist(path("libs", "billing", "test", "test_helper.rb"))
    expect(File.read(path("libs", "billing", "Rakefile"))).to include("cacheable_task :test")
    expect(File.read(path("libs", "core", "Rakefile"))).to include("cacheable_task :spec", "task :bootstrap")
  end

  it "rwm new refuses a bad name, an existing package, and a name used by the other kind" do
    expect_exit(rwm("new", "lib", "Auth", dir: dir), 2)
    expect(rwm("new", "lib", "core", dir: dir).success?).to be false
    expect(rwm("new", "app", "core", dir: dir).success?).to be false
    expect(File).not_to exist(path("apps", "core"))
  end

  it "rwm new --test=none scaffolds no test framework" do
    expect_ok(rwm("new", "lib", "notes", "--test=none", dir: dir))

    expect(File).not_to exist(path("libs", "notes", "spec"))
    expect(File).not_to exist(path("libs", "notes", "test"))
    expect(File.read(path("libs", "notes", "Rakefile"))).not_to include("cacheable_task")
    FileUtils.rm_rf(path("libs", "notes"))
  end

  it "rwm_lib declares dependencies, and bootstrap installs every package" do
    use_lib("libs/auth/Gemfile", "core")
    use_lib("apps/web/Gemfile", "auth")
    write(path("libs", "core", "lib", "core.rb"), "module Core\n  def self.answer = 42\nend\n")
    write(path("libs", "auth", "lib", "auth.rb"), %(require "core"\n\nmodule Auth\n  def self.answer = Core.answer\nend\n))
    write(path("libs", "core", "spec", "core_spec.rb"), <<~RUBY)
      require "spec_helper"
      require "core"

      RSpec.describe Core do
        it("answers") { expect(Core.answer).to eq(42) }
      end
    RUBY
    write(path("libs", "auth", "spec", "auth_spec.rb"), <<~RUBY)
      require "spec_helper"
      require "auth"

      RSpec.describe Auth do
        it("asks core") { expect(Auth.answer).to eq(42) }
      end
    RUBY
    # web names only auth; core reaches it through auth's Gemfile.
    write(path("apps", "web", "spec", "web_spec.rb"), <<~RUBY)
      require "spec_helper"
      require "auth"
      require "core"

      RSpec.describe "web" do
        it("sees auth and, transitively, core") { expect([Auth.answer, Core.answer]).to eq([42, 42]) }
      end
    RUBY
    write(path("libs", "billing", "test", "billing_test.rb"), <<~RUBY)
      require_relative "test_helper"

      class BillingTest < Minitest::Test
        def test_adds = assert_equal(4, 2 + 2)
      end
    RUBY

    result = expect_ok(rwm("bootstrap", dir: dir))

    expect(result.out).to include("Graph saved to .rwm/graph.json (4 packages, 3 edges)")
    expect(%w[libs/core libs/auth libs/billing apps/web].map { |p| File.exist?(path(p, "Gemfile.lock")) }).to all(be true)
  end

  it "rwm list, info and graph show the graph built from the Gemfiles" do
    expect(expect_ok(rwm("list", dir: dir)).out).to eq(<<~TEXT)
      Name     Type  Path          Dependencies
      -------  ----  ------------  ------------
      auth     lib   libs/auth     core
      billing  lib   libs/billing  (none)
      core     lib   libs/core     (none)
      web      app   apps/web      auth, core
    TEXT

    expect(expect_ok(rwm("info", "auth", dir: dir)).out).to eq(<<~TEXT)
      Package:      auth
      Type:         lib
      Path:         libs/auth
      Has Rakefile: yes
      Dependencies: core
      Dependents:   web
    TEXT

    dot = expect_ok(rwm("graph", "--dot", dir: dir)).out
    expect(dot.lines.map(&:strip).select { |l| l.include?("->") }).to contain_exactly(
      %("auth" -> "core";), %("web" -> "auth";), %("web" -> "core";)
    )
    mermaid = expect_ok(rwm("graph", "--mermaid", dir: dir)).out
    expect(mermaid.lines.map(&:strip).select { |l| l.include?("-->") }).to contain_exactly(
      "auth --> core", "web --> auth", "web --> core"
    )
  end

  it "rwm check passes a workspace that keeps the conventions" do
    expect(expect_ok(rwm("check", dir: dir)).out).to include("All conventions passed.")
  end

  it "rwm spec runs the task in every package that defines it" do
    result = expect_ok(rwm("spec", dir: dir))

    %w[core auth web].each { |name| expect(result.out).to include("[#{name}] 1 example, 0 failures") }
    expect(result.out).to include("4 package(s): 3 passed, 1 skipped (no task).")
  end

  it "rwm test runs the minitest package" do
    result = expect_ok(rwm("test", dir: dir))

    expect(result.out).to include("[billing] 1 runs, 1 assertions, 0 failures")
    expect(result.out).to include("4 package(s): 1 passed, 3 skipped (no task).")
  end

  it "a second run is served from the cache" do
    result = expect_ok(rwm("spec", dir: dir))

    expect(result.out.lines.map(&:strip)).to include("[auth] cached", "[core] cached", "[web] cached")
    expect(result.out).to include("Every package that defines `spec` is cached. Nothing to run.")
  end

  it "changing a library re-runs it and everything that depends on it, and nothing else" do
    write(path("libs", "auth", "lib", "auth", "extra.rb"), "# changed\n")

    result = expect_ok(rwm("spec", dir: dir))

    expect(result.out.lines.map(&:strip)).to include("[core] cached")
    expect(result.out).to include("[auth] 1 example, 0 failures", "[web] 1 example, 0 failures")
  end

  it "rwm cache clean <pkg> forgets one package, and --no-cache runs everything" do
    expect_ok(rwm("cache", "clean", "core", dir: dir))
    after_clean = expect_ok(rwm("spec", dir: dir)).out
    expect(after_clean).to include("[core] 1 example, 0 failures")
    expect(after_clean.lines.map(&:strip)).to include("[auth] cached", "[web] cached")

    no_cache = expect_ok(rwm("spec", "--no-cache", dir: dir)).out
    %w[core auth web].each { |name| expect(no_cache).to include("[#{name}] 1 example, 0 failures") }
  end

  it "runs a package only after the packages it depends on" do
    marker = path("core-finished")
    write(path("libs", "core", "spec", "slow_spec.rb"), <<~RUBY)
      RSpec.describe "slow core" do
        it("finishes last") { sleep 1; File.write(#{marker.inspect}, "") }
      end
    RUBY
    write(path("libs", "auth", "spec", "order_spec.rb"), <<~RUBY)
      RSpec.describe "order" do
        it("starts after core") { expect(File).to exist(#{marker.inspect}) }
      end
    RUBY

    expect_ok(rwm("spec", "--no-cache", dir: dir))
  ensure
    FileUtils.rm_f([marker, path("libs", "core", "spec", "slow_spec.rb"), path("libs", "auth", "spec", "order_spec.rb")])
  end

  it "a failure skips the packages that depend on it and exits 1" do
    broken = path("libs", "core", "spec", "broken_spec.rb")
    write(broken, %(RSpec.describe("broken") { it("fails") { expect(1).to eq(2) } }\n))

    result = expect_exit(rwm("spec", "--no-cache", dir: dir), 1)

    expect(result.out).to include("4 package(s): 1 failed, 2 skipped (dep failed), 1 skipped (no task).")
    expect(result.err).to include("Failed:\n  - core\n")
  ensure
    FileUtils.rm_f(broken)
  end

  it "--buffered prints each package's output as one labelled block" do
    result = expect_ok(rwm("spec", "--no-cache", "--buffered", dir: dir))

    expect(result.out.lines.map(&:strip)).to include("==> [core]", "==> [auth]", "==> [web]")
  end

  it "--dry-run lists what would run and runs nothing" do
    result = expect_ok(rwm("spec", "--no-cache", "--dry-run", dir: dir))

    expect(result.out).to include("Dry run: would run `rake spec` on 3 package(s):")
    expect(result.out).not_to include("examples")
  end

  it "a task defined nowhere exits 7, and an unknown package exits 4" do
    expect_exit(rwm("specc", dir: dir), 7)
    expect_exit(rwm("spec", "nosuch", dir: dir), 4)
  end
end
