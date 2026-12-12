# frozen_string_literal: true

require "spec_helper"

RSpec.describe Rwm::TaskCache do
  describe "#content_hash" do
    it "produces a deterministic hash for the same content" do
      Dir.mktmpdir do |dir|
        create_fixture_workspace(dir, packages: { auth: { type: :lib } })
        workspace = Rwm::Workspace.find(dir)
        graph = Rwm::DependencyGraph.build(workspace)
        pkg = workspace.find_package("auth")

        cache = described_class.new(workspace, graph)
        hash1 = cache.content_hash(pkg)
        hash2 = cache.content_hash(pkg)

        expect(hash1).to eq(hash2)
        expect(hash1).to match(/\A[0-9a-f]{64}\z/) # SHA256 hex
      end
    end

    it "changes when a source file changes" do
      Dir.mktmpdir do |dir|
        create_fixture_workspace(dir, packages: { auth: { type: :lib } })
        workspace = Rwm::Workspace.find(dir)
        graph = Rwm::DependencyGraph.build(workspace)
        pkg = workspace.find_package("auth")

        hash_before = described_class.new(workspace, graph).content_hash(pkg)

        File.write(File.join(pkg.path, "lib", "auth.rb"), "module Auth; end # changed")

        hash_after = described_class.new(workspace, graph).content_hash(pkg)

        expect(hash_before).not_to eq(hash_after)
      end
    end

    it "hashes non-ASCII file names the same when the locale encoding is US-ASCII (LC_ALL=C)" do
      Dir.mktmpdir do |dir|
        create_fixture_workspace(dir, packages: { auth: { type: :lib } })
        workspace = Rwm::Workspace.find(dir)
        graph = Rwm::DependencyGraph.build(workspace)
        pkg = workspace.find_package("auth")
        File.write(File.join(pkg.path, "lib", "café.rb"), "x")

        utf8_hash = described_class.new(workspace, graph).content_hash(pkg)
        c_locale_hash = with_c_locale_encoding { described_class.new(workspace, graph).content_hash(pkg) }

        expect(c_locale_hash).to eq(utf8_hash)
      end
    end

    it "hashes a package while another part of the graph has a cycle" do
      Dir.mktmpdir do |dir|
        create_fixture_workspace(dir, packages: {
          auth: { type: :lib, deps: [:billing] },
          billing: { type: :lib, deps: [:auth] },
          core: { type: :lib }
        })
        workspace = Rwm::Workspace.find(dir)
        graph = Rwm::DependencyGraph.build(workspace)

        expect(described_class.new(workspace, graph).content_hash(workspace.find_package("core"))).to match(/\A\h{64}\z/)
      end
    end

    it "changes when a dependency's source changes" do
      Dir.mktmpdir do |dir|
        create_fixture_workspace(dir, packages: {
          auth: { type: :lib },
          billing: { type: :lib, deps: [:auth] }
        })
        workspace = Rwm::Workspace.find(dir)
        graph = Rwm::DependencyGraph.build(workspace)

        billing = workspace.find_package("billing")
        hash_before = described_class.new(workspace, graph).content_hash(billing)

        # Change auth (a dependency of billing)
        auth = workspace.find_package("auth")
        File.write(File.join(auth.path, "lib", "auth.rb"), "module Auth; end # changed")

        hash_after = described_class.new(workspace, graph).content_hash(billing)

        expect(hash_before).not_to eq(hash_after)
      end
    end

    it "produces a stable hash across chunk boundaries on multi-MB files" do
      Dir.mktmpdir do |dir|
        create_fixture_workspace(dir, packages: { auth: { type: :lib } })
        workspace = Rwm::Workspace.find(dir)
        pkg = workspace.find_package("auth")

        # 1 MiB of varied bytes — spans ~16 read chunks at 64 KiB each.
        big_path = File.join(pkg.path, "lib", "big_fixture.bin")
        File.binwrite(big_path, (0..255).to_a.pack("C*") * 4096)

        # Stage so git ls-files picks it up (source_files relies on git).
        Dir.chdir(pkg.path) { system("git", "add", "lib/big_fixture.bin", out: File::NULL, err: File::NULL) }

        graph = Rwm::DependencyGraph.build(workspace)

        hash_1 = described_class.new(workspace, graph).content_hash(pkg)
        hash_2 = described_class.new(workspace, graph).content_hash(pkg)

        expect(hash_1).to eq(hash_2)
        expect(hash_1).to match(/\A[0-9a-f]{64}\z/)
      end
    end

    it "salts the hash with CACHE_HASH_VERSION so a scheme change invalidates old caches" do
      Dir.mktmpdir do |dir|
        create_fixture_workspace(dir, packages: { auth: { type: :lib } })
        workspace = Rwm::Workspace.find(dir)
        graph = Rwm::DependencyGraph.build(workspace)
        pkg = workspace.find_package("auth")

        hash_v1 = described_class.new(workspace, graph).content_hash(pkg)

        stub_const("#{described_class}::CACHE_HASH_VERSION", "v2")
        hash_v2 = described_class.new(workspace, graph).content_hash(pkg)

        expect(hash_v1).not_to eq(hash_v2)
      end
    end

    it "differs between packages with different content" do
      Dir.mktmpdir do |dir|
        create_fixture_workspace(dir, packages: {
          auth: { type: :lib },
          billing: { type: :lib }
        })
        workspace = Rwm::Workspace.find(dir)
        graph = Rwm::DependencyGraph.build(workspace)

        auth_hash = described_class.new(workspace, graph).content_hash(workspace.find_package("auth"))
        billing_hash = described_class.new(workspace, graph).content_hash(workspace.find_package("billing"))

        expect(auth_hash).not_to eq(billing_hash)
      end
    end

    it "raises CacheError when a dep's hash is missing from the topological iteration" do
      Dir.mktmpdir do |dir|
        create_fixture_workspace(dir, packages: {
          auth: { type: :lib },
          billing: { type: :lib, deps: [:auth] }
        })
        workspace = Rwm::Workspace.find(dir)
        graph = Rwm::DependencyGraph.build(workspace)
        billing = workspace.find_package("billing")

        # Simulate a stale graph: topological_order silently omits the dep
        # so its hash is never memoised before we try to consume it.
        allow(graph).to receive(:subgraph).and_wrap_original do |original, *args|
          original.call(*args).tap { |sub| allow(sub).to receive(:topological_order).and_return(["billing"]) }
        end

        cache = described_class.new(workspace, graph)
        expect { cache.content_hash(billing) }
          .to raise_error(Rwm::CacheError, /Missing memoised hash for dep 'auth'/)
      end
    end
  end

  describe "#cached? and #store" do
    it "returns false when nothing is cached" do
      Dir.mktmpdir do |dir|
        create_fixture_workspace(dir, packages: { auth: { type: :lib } })
        workspace = Rwm::Workspace.find(dir)
        graph = Rwm::DependencyGraph.build(workspace)
        cache = described_class.new(workspace, graph)
        pkg = workspace.find_package("auth")

        expect(cache.cached?(pkg, "test")).to be false
      end
    end

    it "returns true after storing a successful run" do
      Dir.mktmpdir do |dir|
        create_fixture_workspace(dir, packages: { auth: { type: :lib } })
        workspace = Rwm::Workspace.find(dir)
        graph = Rwm::DependencyGraph.build(workspace)
        cache = described_class.new(workspace, graph)
        pkg = workspace.find_package("auth")

        cache.store(pkg, "test")

        expect(cache.cached?(pkg, "test")).to be true
      end
    end

    it "invalidates when source changes after storing" do
      Dir.mktmpdir do |dir|
        create_fixture_workspace(dir, packages: { auth: { type: :lib } })
        workspace = Rwm::Workspace.find(dir)
        graph = Rwm::DependencyGraph.build(workspace)
        pkg = workspace.find_package("auth")

        cache1 = described_class.new(workspace, graph)
        cache1.store(pkg, "test")

        # Change a file
        File.write(File.join(pkg.path, "lib", "auth.rb"), "module Auth; end # changed")

        # New cache instance (fresh hashes)
        cache2 = described_class.new(workspace, graph)
        expect(cache2.cached?(pkg, "test")).to be false
      end
    end

    it "caches different tasks independently" do
      Dir.mktmpdir do |dir|
        create_fixture_workspace(dir, packages: { auth: { type: :lib } })
        workspace = Rwm::Workspace.find(dir)
        graph = Rwm::DependencyGraph.build(workspace)
        cache = described_class.new(workspace, graph)
        pkg = workspace.find_package("auth")

        cache.store(pkg, "test")

        expect(cache.cached?(pkg, "test")).to be true
        expect(cache.cached?(pkg, "build")).to be false
      end
    end

    it "invalidates dependents when a dependency changes" do
      Dir.mktmpdir do |dir|
        create_fixture_workspace(dir, packages: {
          auth: { type: :lib },
          billing: { type: :lib, deps: [:auth] }
        })
        workspace = Rwm::Workspace.find(dir)
        graph = Rwm::DependencyGraph.build(workspace)

        auth = workspace.find_package("auth")
        billing = workspace.find_package("billing")

        cache1 = described_class.new(workspace, graph)
        cache1.store(auth, "test")
        cache1.store(billing, "test")

        expect(cache1.cached?(billing, "test")).to be true

        # Change auth
        File.write(File.join(auth.path, "lib", "auth.rb"), "module Auth; end # changed")

        cache2 = described_class.new(workspace, graph)
        expect(cache2.cached?(auth, "test")).to be false
        expect(cache2.cached?(billing, "test")).to be false
      end
    end

    it "stores cache files in .rwm/cache/" do
      Dir.mktmpdir do |dir|
        create_fixture_workspace(dir, packages: { auth: { type: :lib } })
        workspace = Rwm::Workspace.find(dir)
        graph = Rwm::DependencyGraph.build(workspace)
        cache = described_class.new(workspace, graph)
        pkg = workspace.find_package("auth")

        cache.store(pkg, "test")

        cache_file = File.join(dir, ".rwm", "cache", "auth-test")
        expect(File.exist?(cache_file)).to be true
        expect(File.read(cache_file)).to match(/\A[0-9a-f]{64}\z/)
      end
    end
  end

  describe "#outputs_exist?" do
    it "returns true when output files match the pattern" do
      Dir.mktmpdir do |dir|
        create_fixture_workspace(dir, packages: { auth: { type: :lib } })
        workspace = Rwm::Workspace.find(dir)
        graph = Rwm::DependencyGraph.build(workspace)
        cache = described_class.new(workspace, graph)
        pkg = workspace.find_package("auth")

        # Create an output file matching the pattern
        FileUtils.mkdir_p(File.join(pkg.path, "pkg"))
        File.write(File.join(pkg.path, "pkg", "auth-0.1.0.gem"), "fake gem")

        expect(cache.outputs_exist?(pkg, "pkg/*.gem")).to be true
      end
    end

    it "returns false when no output files match" do
      Dir.mktmpdir do |dir|
        create_fixture_workspace(dir, packages: { auth: { type: :lib } })
        workspace = Rwm::Workspace.find(dir)
        graph = Rwm::DependencyGraph.build(workspace)
        cache = described_class.new(workspace, graph)
        pkg = workspace.find_package("auth")

        expect(cache.outputs_exist?(pkg, "pkg/*.gem")).to be false
      end
    end
  end

  describe "#cached? with output verification" do
    it "invalidates when declared outputs are missing" do
      Dir.mktmpdir do |dir|
        create_fixture_workspace(dir, packages: { auth: { type: :lib } })
        workspace = Rwm::Workspace.find(dir)
        graph = Rwm::DependencyGraph.build(workspace)
        cache = described_class.new(workspace, graph)
        pkg = workspace.find_package("auth")

        # Store the cache
        cache.store(pkg, "build")

        # Stub cache_declarations to return output pattern
        allow(cache).to receive(:cache_declarations).with(pkg).and_return({
          "build" => { "output" => "pkg/*.gem" }
        })

        # No output files exist → should be false
        expect(cache.cached?(pkg, "build")).to be false
      end
    end

    it "returns true when declared outputs exist" do
      Dir.mktmpdir do |dir|
        create_fixture_workspace(dir, packages: { auth: { type: :lib } })
        workspace = Rwm::Workspace.find(dir)
        graph = Rwm::DependencyGraph.build(workspace)
        cache = described_class.new(workspace, graph)
        pkg = workspace.find_package("auth")

        # Store the cache
        cache.store(pkg, "build")

        # Create output files
        FileUtils.mkdir_p(File.join(pkg.path, "pkg"))
        File.write(File.join(pkg.path, "pkg", "auth-0.1.0.gem"), "fake gem")

        # Stub cache_declarations to return output pattern
        allow(cache).to receive(:cache_declarations).with(pkg).and_return({
          "build" => { "output" => "pkg/*.gem" }
        })

        expect(cache.cached?(pkg, "build")).to be true
      end
    end
  end

  describe "#content_hash thread safety" do
    it "produces consistent results when called from multiple threads" do
      Dir.mktmpdir do |dir|
        create_fixture_workspace(dir, packages: {
          auth: { type: :lib },
          billing: { type: :lib, deps: [:auth] }
        })
        workspace = Rwm::Workspace.find(dir)
        graph = Rwm::DependencyGraph.build(workspace)
        cache = described_class.new(workspace, graph)

        billing = workspace.find_package("billing")
        results = []
        mutex = Mutex.new

        threads = 10.times.map do
          Thread.new do
            hash = cache.content_hash(billing)
            mutex.synchronize { results << hash }
          end
        end
        threads.each(&:join)

        expect(results.uniq.size).to eq(1)
        expect(results.first).to match(/\A[0-9a-f]{64}\z/)
      end
    end
  end

  describe "#content_hash with deep dependency chains" do
    it "iterates rather than recurses — a 1000-package chain does not raise SystemStackError" do
      Dir.mktmpdir do |dir|
        create_fixture_workspace(dir, packages: { root: { type: :lib } })
        workspace = Rwm::Workspace.find(dir)
        real_root = workspace.find_package("root")

        graph = Rwm::DependencyGraph.new
        graph.add_package(real_root)

        chain_size = 1000
        stub_struct = Struct.new(:name, :path)
        stub_packages = (1...chain_size).map do |i|
          pkg = stub_struct.new("pkg_#{i}", real_root.path)
          graph.add_package(pkg)
          pkg
        end

        graph.add_edge("pkg_1", "root")
        (2...chain_size).each { |i| graph.add_edge("pkg_#{i}", "pkg_#{i - 1}") }

        # Single dispatching stub avoids O(N²) RSpec mock matching on chain_size .with(...) calls.
        lookup = stub_packages.each_with_object("root" => real_root) { |sp, h| h[sp.name] = sp }
        allow(workspace).to receive(:find_package) { |name| lookup.fetch(name) }

        cache = described_class.new(workspace, graph)
        allow(cache).to receive(:source_files).and_return([])

        expect { cache.content_hash(stub_packages.last) }.not_to raise_error
      end
    end
  end

  describe "#content_hash with missing dependency" do
    it "raises PackageNotFoundError when a dependency is missing" do
      Dir.mktmpdir do |dir|
        create_fixture_workspace(dir, packages: {
          auth: { type: :lib },
          billing: { type: :lib, deps: [:auth] }
        })
        workspace = Rwm::Workspace.find(dir)
        graph = Rwm::DependencyGraph.build(workspace)

        # Delete the auth package directory after building the graph
        FileUtils.rm_rf(File.join(dir, "libs", "auth"))

        # Force a fresh workspace that won't find auth
        fresh_workspace = Rwm::Workspace.find(dir)
        cache = described_class.new(fresh_workspace, graph)
        billing = fresh_workspace.find_package("billing")

        expect { cache.content_hash(billing) }.to raise_error(Rwm::PackageNotFoundError)
      end
    end
  end

  describe "#cacheable?" do
    it "returns true for tasks declared via cache_declarations" do
      Dir.mktmpdir do |dir|
        create_fixture_workspace(dir, packages: { auth: { type: :lib } })
        workspace = Rwm::Workspace.find(dir)
        graph = Rwm::DependencyGraph.build(workspace)
        cache = described_class.new(workspace, graph)
        pkg = workspace.find_package("auth")

        allow(cache).to receive(:cache_declarations).with(pkg).and_return({
          "spec" => { "output" => nil }
        })

        expect(cache.cacheable?(pkg, "spec")).to be true
        expect(cache.cacheable?(pkg, "bootstrap")).to be false
      end
    end
  end

  describe "#preload_declarations" do
    it "populates declarations for all packages in parallel" do
      Dir.mktmpdir do |dir|
        create_fixture_workspace(dir, packages: {
          auth: { type: :lib },
          billing: { type: :lib }
        })
        workspace = Rwm::Workspace.find(dir)
        graph = Rwm::DependencyGraph.build(workspace)
        cache = described_class.new(workspace, graph)

        ok_status = instance_double(Process::Status, success?: true)
        allow(Rwm::Subprocess).to receive(:capture3)
          .with(hash_including("BUNDLE_GEMFILE"), "bundle", "exec", "rake", "rwm:cache_config", chdir: anything)
          .and_return(['{"spec": {}}', "", ok_status])

        cache.preload_declarations(workspace.packages)

        # Both packages should now be cached — no further shell-outs needed
        auth = workspace.find_package("auth")
        billing = workspace.find_package("billing")
        expect(cache.cacheable?(auth, "spec")).to be true
        expect(cache.cacheable?(billing, "spec")).to be true
      end
    end

    it "shells out only once per package even with preload" do
      Dir.mktmpdir do |dir|
        create_fixture_workspace(dir, packages: { auth: { type: :lib } })
        workspace = Rwm::Workspace.find(dir)
        graph = Rwm::DependencyGraph.build(workspace)
        cache = described_class.new(workspace, graph)
        pkg = workspace.find_package("auth")

        ok_status = instance_double(Process::Status, success?: true)
        allow(Rwm::Subprocess).to receive(:capture3)
          .with(hash_including("BUNDLE_GEMFILE"), "bundle", "exec", "rake", "rwm:cache_config", chdir: pkg.path)
          .and_return(['{"spec": {}}', "", ok_status])

        cache.preload_declarations([pkg])
        cache.cache_declarations(pkg)
        cache.cache_declarations(pkg)

        expect(Rwm::Subprocess).to have_received(:capture3)
          .with(hash_including("BUNDLE_GEMFILE"), "bundle", "exec", "rake", "rwm:cache_config", chdir: pkg.path)
          .once
      end
    end
  end

  describe "#cache_declarations memoization" do
    it "returns memoized result on second call" do
      Dir.mktmpdir do |dir|
        create_fixture_workspace(dir, packages: { auth: { type: :lib } })
        workspace = Rwm::Workspace.find(dir)
        graph = Rwm::DependencyGraph.build(workspace)
        cache = described_class.new(workspace, graph)
        pkg = workspace.find_package("auth")

        allow(Rwm::Subprocess).to receive(:capture3)
          .with(hash_including("BUNDLE_GEMFILE"), "bundle", "exec", "rake", "rwm:cache_config", chdir: pkg.path)
          .and_return(['{"spec": {}}', "", instance_double(Process::Status, success?: true)])

        result1 = cache.cache_declarations(pkg)
        result2 = cache.cache_declarations(pkg)

        expect(result1).to eq(result2)
        expect(Rwm::Subprocess).to have_received(:capture3).once
      end
    end
  end

  describe "#content_hash with git ls-files failure" do
    it "produces a hash even when git ls-files fails" do
      Dir.mktmpdir do |dir|
        create_fixture_workspace(dir, packages: { auth: { type: :lib } })
        workspace = Rwm::Workspace.find(dir)
        graph = Rwm::DependencyGraph.build(workspace)
        cache = described_class.new(workspace, graph)
        pkg = workspace.find_package("auth")

        fail_status = instance_double(Process::Status, success?: false)
        allow(Open3).to receive(:capture3)
          .with("git", "ls-files", "-z", "--cached", "--others", "--exclude-standard", chdir: pkg.path)
          .and_return(["", "error", fail_status])

        # Should still produce a hash (just of zero files + deps)
        hash = cache.content_hash(pkg)
        expect(hash).to match(/\A[0-9a-f]{64}\z/)
      end
    end
  end

  describe "#cache_declarations" do
    it "returns empty hash when rake command fails" do
      Dir.mktmpdir do |dir|
        create_fixture_workspace(dir, packages: { auth: { type: :lib } })
        workspace = Rwm::Workspace.find(dir)
        graph = Rwm::DependencyGraph.build(workspace)
        cache = described_class.new(workspace, graph)
        pkg = workspace.find_package("auth")

        allow(Rwm::Subprocess).to receive(:capture3)
          .with(hash_including("BUNDLE_GEMFILE"), "bundle", "exec", "rake", "rwm:cache_config", chdir: pkg.path)
          .and_return(["", "error", instance_double(Process::Status, success?: false)])

        expect(cache.cache_declarations(pkg)).to eq({})
      end
    end

    it "returns empty hash when output is invalid JSON" do
      Dir.mktmpdir do |dir|
        create_fixture_workspace(dir, packages: { auth: { type: :lib } })
        workspace = Rwm::Workspace.find(dir)
        graph = Rwm::DependencyGraph.build(workspace)
        cache = described_class.new(workspace, graph)
        pkg = workspace.find_package("auth")

        allow(Rwm::Subprocess).to receive(:capture3)
          .with(hash_including("BUNDLE_GEMFILE"), "bundle", "exec", "rake", "rwm:cache_config", chdir: pkg.path)
          .and_return(["not json{", "", instance_double(Process::Status, success?: true)])

        expect(cache.cache_declarations(pkg)).to eq({})
      end
    end

    it "returns empty hash when output is empty" do
      Dir.mktmpdir do |dir|
        create_fixture_workspace(dir, packages: { auth: { type: :lib } })
        workspace = Rwm::Workspace.find(dir)
        graph = Rwm::DependencyGraph.build(workspace)
        cache = described_class.new(workspace, graph)
        pkg = workspace.find_package("auth")

        allow(Rwm::Subprocess).to receive(:capture3)
          .with(hash_including("BUNDLE_GEMFILE"), "bundle", "exec", "rake", "rwm:cache_config", chdir: pkg.path)
          .and_return(["", "", instance_double(Process::Status, success?: true)])

        expect(cache.cache_declarations(pkg)).to eq({})
      end
    end
  end
end
