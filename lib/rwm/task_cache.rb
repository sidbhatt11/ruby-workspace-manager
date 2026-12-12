# frozen_string_literal: true

require "digest"
require "etc"
require "fileutils"
require "json"
require "open3"

module Rwm
  class TaskCache
    # Salt: bump when the hashing scheme changes (file ordering, what gets
    # included, normalisation rules) so existing caches become misses rather
    # than wrong hits.
    CACHE_HASH_VERSION = "v1"

    def self.clean(workspace, package_name: nil)
      cache_dir = File.join(workspace.root, ".rwm", "cache")
      return unless Dir.exist?(cache_dir)

      if package_name
        Dir.glob(File.join(cache_dir, "#{package_name}-*")).each { |f| File.delete(f) }
      else
        Dir.glob(File.join(cache_dir, "*")).each { |f| File.delete(f) }
      end
    end

    def initialize(workspace, graph)
      @workspace = workspace
      @graph = graph
      @cache_dir = File.join(workspace.root, ".rwm", "cache")
      @content_hashes = {}
      @content_hash_mutex = Mutex.new
      @cache_declarations = {}
      @declarations_mutex = Mutex.new
    end

    # Returns true if the task is declared cacheable in the package's Rakefile
    def cacheable?(package, task)
      declarations = cache_declarations(package)
      declarations.key?(task)
    end

    # Returns true if the (package, task) pair is cached and inputs haven't changed.
    # Also verifies declared outputs exist (if any).
    def cached?(package, task)
      stored = read_stored_hash(package, task)
      unless stored
        Rwm.debug("cache miss: #{package.name}:#{task} (no stored hash)")
        return false
      end

      current = content_hash(package)
      unless stored == current
        Rwm.debug("cache miss: #{package.name}:#{task} (hash changed)")
        return false
      end

      # If outputs are declared, they must exist
      decl = cache_declarations(package)[task]
      if decl && decl["output"]
        unless outputs_exist?(package, decl["output"])
          Rwm.debug("cache miss: #{package.name}:#{task} (outputs missing)")
          return false
        end
      end

      Rwm.debug("cache hit: #{package.name}:#{task}")
      true
    end

    # Store the current content hash after a successful task run
    def store(package, task)
      Rwm.debug("cache store: #{package.name}:#{task}")
      FileUtils.mkdir_p(@cache_dir)
      path = cache_file(package, task)
      File.write(path, content_hash(package))
    end

    # Check if declared output files/globs exist in the package directory
    def outputs_exist?(package, output_pattern)
      matches = Dir.glob(File.join(package.path, output_pattern))
      !matches.empty?
    end

    # Compute a content hash for a package: SHA256 of all source files + dependency hashes.
    # Walks `package` and its transitive deps in topological order (deps before dependents)
    # so each dep's hash is memoised before any package that depends on it is hashed —
    # avoids the unbounded recursion of the natural recursive formulation on deep chains.
    def content_hash(package)
      cached = read_memoised_hash(package.name)
      return cached if cached

      needed = @graph.transitive_dependencies(package.name).to_set
      needed << package.name

      @graph.subgraph(needed).topological_order.each do |name|
        next unless needed.include?(name)
        next if read_memoised_hash(name)

        pkg = name == package.name ? package : @workspace.find_package(name)
        computed = compute_single_package_hash(pkg)
        @content_hash_mutex.synchronize { @content_hashes[pkg.name] ||= computed }
      end

      read_memoised_hash(package.name)
    end

    # Preload cache declarations for multiple packages in parallel.
    # Warms the memoization hash so subsequent cacheable?/cached? calls are instant.
    def preload_declarations(packages)
      pending = packages.reject { |pkg| @cache_declarations.key?(pkg.name) }
      return if pending.empty?

      Rwm.debug("cache declarations: preloading #{pending.size} package(s) in parallel")
      concurrency = [Etc.nprocessors, pending.size].min
      threads = []

      pending.each_slice((pending.size.to_f / concurrency).ceil) do |batch|
        threads << Thread.new do
          batch.each { |pkg| cache_declarations(pkg) }
        end
      end

      Subprocess.join_workers(threads)
    end

    # Discover cacheable task declarations by running `bundle exec rake rwm:cache_config`
    def cache_declarations(package)
      @declarations_mutex.synchronize do
        return @cache_declarations[package.name] if @cache_declarations.key?(package.name)
      end

      Rwm.debug("cache declarations: discovering for #{package.name}")
      output, _, status = Subprocess.capture3(Rwm.bundle_env(package.path), "bundle", "exec", "rake", "rwm:cache_config", chdir: package.path)
      result = if status.success? && !output.strip.empty?
                 JSON.parse(output.strip)
               else
                 {}
               end

      @declarations_mutex.synchronize do
        @cache_declarations[package.name] = result
      end
    rescue JSON::ParserError
      @declarations_mutex.synchronize do
        @cache_declarations[package.name] = {}
      end
    end

    private

    def read_memoised_hash(name)
      @content_hash_mutex.synchronize { @content_hashes[name] }
    end

    def compute_single_package_hash(package)
      digest = Digest::SHA256.new
      digest.update(CACHE_HASH_VERSION)

      # Hash all source files in the package (sorted for determinism).
      # Stream in 64 KiB chunks so multi-MB files don't load whole into memory.
      source_files(package).each do |file|
        rel_path = file.delete_prefix("#{package.path}/")
        digest.update(rel_path)
        File.open(file, "rb") do |f|
          while (chunk = f.read(64 * 1024))
            digest.update(chunk)
          end
        end
      end

      # Dep hashes are guaranteed memoised by the topological iteration in #content_hash.
      # A nil here means the graph and the in-memory state disagree — surface it
      # as a typed cache error rather than a generic TypeError from digest.update(nil).
      @graph.dependencies(package.name).sort.each do |dep_name|
        dep_hash = read_memoised_hash(dep_name)
        raise Rwm::CacheError, "Missing memoised hash for dep '#{dep_name}' of '#{package.name}' (stale dep graph?)" if dep_hash.nil?

        digest.update(dep_hash)
      end

      digest.hexdigest
    end

    def source_files(package)
      # Tracked files + untracked-but-not-ignored files (null-delimited for safe filenames)
      output, _, status = Open3.capture3(
        "git", "ls-files", "-z", "--cached", "--others", "--exclude-standard",
        chdir: package.path
      )
      return [] unless status.success?

      files = Rwm.nul_split(output)
                    .reject(&:empty?)
                    .sort
                    .map { |f| File.join(package.path, f) }
      Rwm.debug("source_files: #{package.name} → #{files.size} file(s)")
      files
    end

    def cache_file(package, task)
      File.join(@cache_dir, "#{package.name}-#{task}")
    end

    def read_stored_hash(package, task)
      path = cache_file(package, task)
      return nil unless File.exist?(path)

      File.read(path).strip
    end
  end
end
