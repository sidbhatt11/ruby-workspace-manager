# frozen_string_literal: true

require "spec_helper"
require "timeout"

RSpec.describe Rwm::DependencyGraph do
  let(:auth)    { Rwm::Package.new(name: "auth", path: "/tmp/libs/auth", type: :lib) }
  let(:billing) { Rwm::Package.new(name: "billing", path: "/tmp/libs/billing", type: :lib) }
  let(:api)     { Rwm::Package.new(name: "api", path: "/tmp/apps/api", type: :app) }

  def build_graph
    graph = described_class.new
    graph.add_package(auth)
    graph.add_package(billing)
    graph.add_package(api)
    graph.add_edge("billing", "auth")
    graph.add_edge("api", "auth")
    graph.add_edge("api", "billing")
    graph
  end

  describe "#add_edge" do
    it "ignores duplicate edges" do
      graph = described_class.new
      graph.add_package(auth)
      graph.add_package(billing)
      graph.add_edge("billing", "auth")
      graph.add_edge("billing", "auth") # duplicate

      expect(graph.dependencies("billing")).to eq(["auth"])
      expect(graph.direct_dependents("auth")).to eq(["billing"])
    end
  end

  describe "#dependencies" do
    it "returns direct dependencies" do
      graph = build_graph
      expect(graph.dependencies("api")).to contain_exactly("auth", "billing")
      expect(graph.dependencies("billing")).to eq(["auth"])
      expect(graph.dependencies("auth")).to be_empty
    end
  end

  describe "#direct_dependents" do
    it "returns packages that depend on the given package" do
      graph = build_graph
      expect(graph.direct_dependents("auth")).to contain_exactly("billing", "api")
      expect(graph.direct_dependents("billing")).to eq(["api"])
      expect(graph.direct_dependents("api")).to be_empty
    end
  end

  describe "#transitive_dependents" do
    it "returns all transitive dependents" do
      graph = build_graph
      expect(graph.transitive_dependents("auth")).to contain_exactly("billing", "api")
    end

    it "returns empty for packages with no dependents" do
      graph = build_graph
      expect(graph.transitive_dependents("api")).to be_empty
    end
  end

  describe "#transitive_dependencies" do
    it "returns all transitive dependencies" do
      graph = build_graph
      expect(graph.transitive_dependencies("api")).to contain_exactly("billing", "auth")
    end

    it "returns direct dependencies for a shallow package" do
      graph = build_graph
      expect(graph.transitive_dependencies("billing")).to contain_exactly("auth")
    end

    it "returns empty for packages with no dependencies" do
      graph = build_graph
      expect(graph.transitive_dependencies("auth")).to be_empty
    end
  end

  describe "#topological_order" do
    it "returns packages in dependency order" do
      graph = build_graph
      order = graph.topological_order

      expect(order.index("auth")).to be < order.index("billing")
      expect(order.index("auth")).to be < order.index("api")
      expect(order.index("billing")).to be < order.index("api")
    end

    it "raises CycleError for cyclic dependencies" do
      graph = described_class.new
      a = Rwm::Package.new(name: "a", path: "/tmp/libs/a", type: :lib)
      b = Rwm::Package.new(name: "b", path: "/tmp/libs/b", type: :lib)
      graph.add_package(a)
      graph.add_package(b)
      graph.add_edge("a", "b")
      graph.add_edge("b", "a")

      expect { graph.topological_order }.to raise_error(Rwm::CycleError)
    end
  end

  describe "#subgraph" do
    it "keeps only the named packages and the edges among them" do
      graph = described_class.new
      %w[a b c].each { |n| graph.add_package(Rwm::Package.new(name: n, path: "/tmp/libs/#{n}", type: :lib)) }
      graph.add_edge("a", "b")
      graph.add_edge("b", "c")

      sub = graph.subgraph(%w[a b])

      expect(sub.packages.keys).to contain_exactly("a", "b")
      expect(sub.dependencies("a")).to eq(["b"])
      expect(sub.dependencies("b")).to be_empty
    end
  end

  describe "#cycles" do
    def graph_with(names, edges)
      graph = described_class.new
      names.each { |n| graph.add_package(Rwm::Package.new(name: n, path: "/tmp/libs/#{n}", type: :lib)) }
      edges.each { |from, to| graph.add_edge(from, to) }
      graph
    end

    it "is empty for an acyclic graph" do
      expect(graph_with(%w[a b c], [%w[a b], %w[b c]]).cycles).to be_empty
    end

    it "lists the members of a cycle in dependency order" do
      graph = graph_with(%w[alpha beta gamma], [%w[alpha beta], %w[beta gamma], %w[gamma alpha]])
      expect(graph.cycles).to eq([%w[alpha beta gamma]])
    end

    it "lists independent cycles separately" do
      graph = graph_with(%w[a b c d e], [%w[a b], %w[b a], %w[c d], %w[d c], %w[e a]])
      expect(graph.cycles).to eq([%w[a b], %w[c d]])
    end

    it "treats a self-dependency as a cycle" do
      expect(graph_with(%w[a], [%w[a a]]).cycles).to eq([%w[a]])
    end

    it "names the cycle in the error raised by topological_order" do
      graph = graph_with(%w[alpha beta], [%w[alpha beta], %w[beta alpha]])
      expect { graph.topological_order }.to raise_error(Rwm::CycleError) do |error|
        expect(error.cycles).to eq([%w[alpha beta]])
        expect(error.message).to eq("Dependency cycle detected: alpha → beta → alpha")
      end
    end

    it "does not call a dependency on an unknown package a cycle" do
      graph = graph_with(%w[a], [%w[a ghost]])

      expect { graph.execution_levels }.to raise_error(Rwm::Error, /ghost/) do |error|
        expect(error).not_to be_a(Rwm::CycleError)
      end
    end

    it "names the cycle in the error raised by execution_levels" do
      graph = graph_with(%w[alpha beta], [%w[alpha beta], %w[beta alpha]])
      expect { graph.execution_levels }.to raise_error(Rwm::CycleError, /alpha → beta → alpha/)
    end
  end

  describe "#execution_levels" do
    it "groups packages by execution level" do
      graph = build_graph
      levels = graph.execution_levels

      expect(levels[0]).to eq(["auth"])
      expect(levels[1]).to eq(["billing"])
      expect(levels[2]).to eq(["api"])
    end

    it "groups independent packages at the same level" do
      graph = described_class.new
      a = Rwm::Package.new(name: "a", path: "/tmp/libs/a", type: :lib)
      b = Rwm::Package.new(name: "b", path: "/tmp/libs/b", type: :lib)
      c = Rwm::Package.new(name: "c", path: "/tmp/apps/c", type: :app)
      graph.add_package(a)
      graph.add_package(b)
      graph.add_package(c)
      graph.add_edge("c", "a")
      graph.add_edge("c", "b")

      levels = graph.execution_levels
      expect(levels[0]).to contain_exactly("a", "b")
      expect(levels[1]).to eq(["c"])
    end

    it "returns empty for empty graph" do
      graph = described_class.new
      expect(graph.execution_levels).to be_empty
    end

    it "raises CycleError for cyclic dependencies" do
      graph = described_class.new
      a = Rwm::Package.new(name: "a", path: "/tmp/libs/a", type: :lib)
      b = Rwm::Package.new(name: "b", path: "/tmp/libs/b", type: :lib)
      graph.add_package(a)
      graph.add_package(b)
      graph.add_edge("a", "b")
      graph.add_edge("b", "a")

      expect { graph.execution_levels }.to raise_error(Rwm::CycleError)
    end
  end

  describe "#to_dot" do
    it "returns a valid DOT digraph" do
      graph = build_graph
      dot = graph.to_dot

      expect(dot).to include("digraph rwm {")
      expect(dot).to include("rankdir=LR;")
      expect(dot).to include('"auth" [label="auth (lib)"];')
      expect(dot).to include('"billing" [label="billing (lib)"];')
      expect(dot).to include('"api" [label="api (app)"];')
      expect(dot).to include('"billing" -> "auth";')
      expect(dot).to include('"api" -> "auth";')
      expect(dot).to include('"api" -> "billing";')
      expect(dot).to include("}")
    end
  end

  describe "#to_mermaid" do
    it "returns a valid Mermaid flowchart" do
      graph = build_graph
      mermaid = graph.to_mermaid

      expect(mermaid).to include("graph LR")
      expect(mermaid).to include('auth["auth (lib)"]')
      expect(mermaid).to include('billing["billing (lib)"]')
      expect(mermaid).to include('api["api (app)"]')
      expect(mermaid).to include("billing --> auth")
      expect(mermaid).to include("api --> auth")
      expect(mermaid).to include("api --> billing")
    end
  end

  describe ".load" do
    it "loads packages and edges from a cached graph.json" do
      Dir.mktmpdir do |dir|
        create_fixture_workspace(dir, packages: {
          auth: { type: :lib },
          billing: { type: :lib, deps: [:auth] },
          api: { type: :app, deps: [:auth, :billing] }
        })

        workspace = Rwm::Workspace.find(dir)
        graph_path = workspace.graph_path

        # Build and save a graph first
        original = described_class.build(workspace)
        original.save(graph_path, dir)

        # Load from cache
        loaded = described_class.load(workspace)

        expect(loaded.packages.keys).to contain_exactly("auth", "billing", "api")
        expect(loaded.dependencies("api")).to contain_exactly("auth", "billing")
        expect(loaded.dependencies("billing")).to eq(["auth"])
        expect(loaded.dependencies("auth")).to be_empty
        expect(loaded.direct_dependents("auth")).to contain_exactly("billing", "api")
      end
    end

    it "falls back to build when graph.json does not exist" do
      Dir.mktmpdir do |dir|
        create_fixture_workspace(dir, packages: {
          auth: { type: :lib },
          billing: { type: :lib }
        })

        workspace = Rwm::Workspace.find(dir)

        # No graph.json exists, should fall back to build
        graph = described_class.load(workspace)

        expect(graph.packages.keys).to contain_exactly("auth", "billing")
        # Should have saved the graph as a side effect
        expect(File.exist?(workspace.graph_path)).to be true
      end
    end

    # Gemfile mtimes are set to the past to show that freshness no longer
    # depends on them: CI cache restores, cp -p and clock skew all leave
    # graph.json newer than Gemfiles that changed.
    def backdate(path)
      past = Time.new(2020, 1, 1)
      File.utime(past, past, path)
    end

    def write_gemfile(workspace, name, deps: [])
      lines = ['source "https://rubygems.org"', "gemspec"] + deps.map { |d| %(gem "#{d}", path: "../#{d}") }
      path = File.join(workspace.root, "libs", name, "Gemfile")
      File.write(path, lines.join("\n") + "\n")
      backdate(path)
    end

    it "rebuilds when a dependency is added to a Gemfile older than graph.json" do
      Dir.mktmpdir do |dir|
        create_fixture_workspace(dir, packages: { alpha: { type: :lib }, beta: { type: :lib } })
        workspace = Rwm::Workspace.find(dir)
        described_class.build(workspace).save(workspace.graph_path, dir)

        write_gemfile(workspace, "alpha", deps: ["beta"])

        expect(described_class.load(workspace).dependencies("alpha")).to eq(["beta"])
      end
    end

    it "rebuilds when a dependency is removed from a Gemfile older than graph.json" do
      Dir.mktmpdir do |dir|
        create_fixture_workspace(dir, packages: { alpha: { type: :lib, deps: [:beta] }, beta: { type: :lib } })
        workspace = Rwm::Workspace.find(dir)
        described_class.build(workspace).save(workspace.graph_path, dir)

        write_gemfile(workspace, "alpha")

        expect(described_class.load(workspace).dependencies("alpha")).to be_empty
      end
    end

    it "rebuilds when a package appears that an unchanged Gemfile already points at" do
      Dir.mktmpdir do |dir|
        create_fixture_workspace(dir, packages: { alpha: { type: :lib } })
        workspace = Rwm::Workspace.find(dir)
        write_gemfile(workspace, "alpha", deps: ["beta"])
        described_class.build(workspace).save(workspace.graph_path, dir)

        FileUtils.mkdir_p(File.join(dir, "libs", "beta"))
        File.write(File.join(dir, "libs", "beta", "beta.gemspec"),
                   %(Gem::Specification.new { |s| s.name = "beta"; s.version = "0.1.0"; s.summary = "beta"; s.authors = ["t"] }\n))
        write_gemfile(workspace, "beta")
        fresh = Rwm::Workspace.find(dir)

        expect(described_class.load(fresh).dependencies("alpha")).to eq(["beta"])
      end
    end

    it "rebuilds when a graph.json from an older rwm has no Gemfile digests" do
      Dir.mktmpdir do |dir|
        create_fixture_workspace(dir, packages: { alpha: { type: :lib, deps: [:beta] }, beta: { type: :lib } })
        workspace = Rwm::Workspace.find(dir)
        FileUtils.mkdir_p(File.dirname(workspace.graph_path))
        File.write(workspace.graph_path, JSON.generate({ "version" => 1, "packages" => {}, "edges" => { "alpha" => [] } }))

        expect(described_class.load(workspace).dependencies("alpha")).to eq(["beta"])
      end
    end

    it "does not trust a graph whose Gemfile changed while it was being built" do
      Dir.mktmpdir do |dir|
        create_fixture_workspace(dir, packages: { alpha: { type: :lib }, beta: { type: :lib } })
        workspace = Rwm::Workspace.find(dir)

        original_parse = Rwm::GemfileParser.method(:parse)
        allow(Rwm::GemfileParser).to receive(:parse) do |path, packages|
          result = original_parse.call(path, packages)
          write_gemfile(workspace, "alpha", deps: ["beta"]) if path.end_with?("libs/alpha/Gemfile")
          result
        end
        described_class.build(workspace).save(workspace.graph_path, dir)
        RSpec::Mocks.space.proxy_for(Rwm::GemfileParser).reset

        expect(described_class.load(workspace).dependencies("alpha")).to eq(["beta"])
      end
    end

    it "uses the cache when no Gemfile changed, even if one was touched" do
      Dir.mktmpdir do |dir|
        create_fixture_workspace(dir, packages: { auth: { type: :lib }, billing: { type: :lib } })
        workspace = Rwm::Workspace.find(dir)
        described_class.build(workspace).save(workspace.graph_path, dir)
        FileUtils.touch(workspace.packages.first.gemfile_path, mtime: Time.now + 60)

        expect(described_class).not_to receive(:build)

        expect(described_class.load(workspace).packages.keys).to contain_exactly("auth", "billing")
      end
    end
  end

  describe ".load with deleted cache file" do
    it "falls back to build when graph.json is deleted after existence check" do
      Dir.mktmpdir do |dir|
        create_fixture_workspace(dir, packages: {
          auth: { type: :lib },
          billing: { type: :lib, deps: [:auth] }
        })

        workspace = Rwm::Workspace.find(dir)

        # Build and save a graph first
        original = described_class.build(workspace)
        original.save(workspace.graph_path, dir)

        # Simulate the file being deleted between the existence check and the read
        allow(described_class).to receive(:read_cache).and_raise(Errno::ENOENT)

        loaded = described_class.load(workspace)
        expect(loaded.packages.keys).to contain_exactly("auth", "billing")
        expect(loaded.dependencies("billing")).to eq(["auth"])
      end
    end
  end

  describe ".load with corrupt cache file" do
    it "falls back to build when graph.json contains invalid JSON" do
      Dir.mktmpdir do |dir|
        create_fixture_workspace(dir, packages: {
          auth: { type: :lib },
          billing: { type: :lib, deps: [:auth] }
        })

        workspace = Rwm::Workspace.find(dir)

        # Write corrupt JSON to graph.json
        graph_path = workspace.graph_path
        FileUtils.mkdir_p(File.dirname(graph_path))
        File.write(graph_path, "not valid json{{{")

        loaded = described_class.load(workspace)
        expect(loaded.packages.keys).to contain_exactly("auth", "billing")
        expect(loaded.dependencies("billing")).to eq(["auth"])
      end
    end
  end

  describe ".load with stale edges" do
    it "skips edges referencing packages that no longer exist" do
      Dir.mktmpdir do |dir|
        create_fixture_workspace(dir, packages: {
          billing: { type: :lib }
        })

        workspace = Rwm::Workspace.find(dir)

        # Write a graph.json that references a deleted package
        graph_path = workspace.graph_path
        FileUtils.mkdir_p(File.dirname(graph_path))
        File.write(graph_path, JSON.generate({
          "version" => 1,
          "packages" => {
            "billing" => { "name" => "billing", "type" => "lib", "path" => "libs/billing" },
            "auth" => { "name" => "auth", "type" => "lib", "path" => "libs/auth" }
          },
          "edges" => { "billing" => ["auth"] }
        }))

        loaded = described_class.load(workspace)
        expect(loaded.packages.keys).to eq(["billing"])
        expect(loaded.dependencies("billing")).to be_empty
        expect(loaded.direct_dependents("auth")).to be_empty
      end
    end
  end

  describe ".load with missing edges key" do
    it "handles JSON without edges key" do
      Dir.mktmpdir do |dir|
        create_fixture_workspace(dir, packages: { auth: { type: :lib } })
        workspace = Rwm::Workspace.find(dir)

        # Write a graph.json that has no "edges" key
        graph_path = workspace.graph_path
        FileUtils.mkdir_p(File.dirname(graph_path))
        File.write(graph_path, JSON.generate({
          "version" => 1,
          "packages" => { "auth" => { "name" => "auth", "type" => "lib", "path" => "libs/auth" } }
        }))

        loaded = described_class.load(workspace)
        expect(loaded.packages.keys).to eq(["auth"])
        expect(loaded.dependencies("auth")).to be_empty
      end
    end
  end

  describe "file locking" do
    it "produces valid JSON under concurrent writes" do
      Dir.mktmpdir do |dir|
        create_fixture_workspace(dir, packages: {
          auth: { type: :lib },
          billing: { type: :lib }
        })

        workspace = Rwm::Workspace.find(dir)
        graph = described_class.build(workspace)
        path = workspace.graph_path

        # Spawn multiple threads writing concurrently
        threads = 5.times.map do
          Thread.new { graph.save(path, dir) }
        end
        threads.each(&:join)

        # The file should always be valid JSON
        data = JSON.parse(File.read(path))
        expect(data["version"]).to eq(2)
        expect(data["packages"]).to have_key("auth")
      end
    end

    # Another process holding a lock on graph.json, even one that never lets go,
    # must not make rwm wait.
    def hold_exclusive_lock(path)
      holder = IO.popen(["ruby", "-e", "File.open(ARGV[0], 'r') { |f| f.flock(File::LOCK_EX); puts 'locked'; $stdout.flush; sleep 30 }", path])
      begin
        holder.gets
        yield
      ensure
        Process.kill("TERM", holder.pid)
        holder.close
      end
    end

    it "loads without waiting while another process holds a lock on graph.json" do
      Dir.mktmpdir do |dir|
        create_fixture_workspace(dir, packages: { auth: { type: :lib } })
        workspace = Rwm::Workspace.find(dir)
        described_class.build(workspace).save(workspace.graph_path, dir)

        loaded = hold_exclusive_lock(workspace.graph_path) { Timeout.timeout(5) { described_class.load(workspace) } }

        expect(loaded.packages.keys).to eq(["auth"])
      end
    end

    it "saves without waiting while another process holds a lock on graph.json" do
      Dir.mktmpdir do |dir|
        create_fixture_workspace(dir, packages: { auth: { type: :lib } })
        workspace = Rwm::Workspace.find(dir)
        graph = described_class.build(workspace)
        graph.save(workspace.graph_path, dir)

        hold_exclusive_lock(workspace.graph_path) { Timeout.timeout(5) { graph.save(workspace.graph_path, dir) } }

        expect(JSON.parse(File.read(workspace.graph_path))["packages"]).to have_key("auth")
      end
    end

    it "writes graph.json with the usual permissions for new files" do
      Dir.mktmpdir do |dir|
        create_fixture_workspace(dir, packages: { auth: { type: :lib } })
        workspace = Rwm::Workspace.find(dir)

        described_class.build(workspace).save(workspace.graph_path, dir)

        expect(File.stat(workspace.graph_path).mode & 0o777).to eq(0o666 & ~File.umask)
      end
    end

    it "leaves no temporary files behind after saving" do
      Dir.mktmpdir do |dir|
        create_fixture_workspace(dir, packages: { auth: { type: :lib } })
        workspace = Rwm::Workspace.find(dir)

        described_class.build(workspace).save(workspace.graph_path, dir)

        expect(Dir.children(File.dirname(workspace.graph_path))).to eq(["graph.json"])
      end
    end
  end

  describe "JSON serialization" do
    it "saves and produces valid JSON structure" do
      Dir.mktmpdir do |dir|
        graph = build_graph
        path = File.join(dir, ".rwm", "graph.json")
        graph.save(path, "/tmp")

        data = JSON.parse(File.read(path))
        expect(data["version"]).to eq(2)
        expect(data["packages"]).to have_key("auth")
        expect(data["edges"]["api"]).to contain_exactly("auth", "billing")
      end
    end

    it "produces correct relative paths when called directly without prior save" do
      graph = build_graph
      data = graph.to_json_data(workspace_root: "/tmp")

      expect(data["packages"]["auth"]["path"]).to eq("libs/auth")
      expect(data["packages"]["billing"]["path"]).to eq("libs/billing")
      expect(data["packages"]["api"]["path"]).to eq("apps/api")
    end
  end
end
