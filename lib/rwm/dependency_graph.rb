# frozen_string_literal: true

require "digest"
require "tsort"
require "json"
require "fileutils"
require "tempfile"
require "time" # Time#iso8601 is core only from Ruby 3.4

module Rwm
  class DependencyGraph
    include TSort

    # Bump when the graph.json format changes, so older files are rebuilt.
    FORMAT_VERSION = 2

    attr_reader :packages, :edges
    attr_writer :gemfile_digests

    def initialize
      @packages = {}   # name => Package
      @edges = {}      # name => [dep_name, ...]
      @dependents = {} # name => [dependent_name, ...]
    end

    def add_package(package)
      @packages[package.name] = package
      @edges[package.name] ||= []
      @dependents[package.name] ||= []
    end

    def add_edge(from_name, to_name)
      @edges[from_name] ||= []
      @edges[from_name] << to_name unless @edges[from_name].include?(to_name)
      @dependents[to_name] ||= []
      @dependents[to_name] << from_name unless @dependents[to_name].include?(from_name)
    end

    # Dependencies of a package (what it depends on)
    def dependencies(name)
      @edges[name] || []
    end

    # Direct dependents of a package (what depends on it)
    def direct_dependents(name)
      @dependents[name] || []
    end

    # Walk the graph to find all transitive dependents
    def transitive_dependents(name)
      visited = Set.new
      queue = [name]

      until queue.empty?
        current = queue.shift
        direct_dependents(current).each do |dep|
          next if visited.include?(dep)

          visited << dep
          queue << dep
        end
      end

      visited.to_a
    end

    # The graph restricted to the named packages and the edges among them.
    def subgraph(names)
      names = names.to_set
      sub = self.class.new
      names.each { |name| sub.add_package(@packages[name]) if @packages.key?(name) }
      sub.packages.each_key do |name|
        dependencies(name).each { |dep| sub.add_edge(name, dep) if names.include?(dep) }
      end
      sub
    end

    # Walk the graph to find all transitive dependencies (what a package transitively depends on)
    def transitive_dependencies(name)
      visited = Set.new
      queue = [name]

      until queue.empty?
        current = queue.shift
        dependencies(current).each do |dep|
          next if visited.include?(dep)

          visited << dep
          queue << dep
        end
      end

      visited.to_a
    end

    # Topological sort (dependencies before dependents)
    def topological_order
      tsort
    rescue TSort::Cyclic
      raise CycleError, cycles
    end

    # One cycle per group of mutually dependent packages, as an ordered list of
    # names: every entry depends on the next, and the last depends on the first.
    # Where cycles overlap, only the shortest loop through the group's
    # alphabetically first member is listed.
    def cycles
      each_strongly_connected_component.filter_map do |component|
        next if component.size == 1 && !dependencies(component.first).include?(component.first)

        cycle_through(component.min, component.to_set)
      end.sort
    end

    # Group packages into execution levels — packages at the same level
    # have no interdependencies and can run in parallel
    def execution_levels
      return [] if @packages.empty?

      remaining = @packages.keys.dup
      placed = Set.new
      levels = []

      until remaining.empty?
        level = remaining.select do |name|
          dependencies(name).all? { |dep| placed.include?(dep) }
        end

        if level.empty?
          found = cycles
          raise CycleError, found unless found.empty?

          unknown = remaining.flat_map { |name| dependencies(name) }.uniq - @packages.keys
          raise Error, "Unable to resolve execution levels: no such package(s) #{unknown.sort.join(", ")}"
        end

        level.each { |name| placed.add(name) }
        levels << level.sort
        remaining -= level
      end

      levels
    end

    # Load graph from cached .rwm/graph.json, falling back to build.
    # Rebuilds unless the cache records the same packages with the same Gemfile
    # contents. Modification times are not trusted: cache restores, cp -p and
    # clock skew all leave graph.json newer than a Gemfile that changed.
    def self.load(workspace)
      path = workspace.graph_path
      unless File.exist?(path)
        Rwm.debug("graph: no cached graph found, building from scratch")
        return build_and_save(workspace)
      end

      Rwm.debug("graph: loading from cache at #{path}")
      begin
        data = JSON.parse(read_cache(path))
      rescue Errno::ENOENT
        Rwm.debug("graph: cache file disappeared, rebuilding")
        return build_and_save(workspace)
      rescue JSON::ParserError
        Rwm.debug("graph: cache file contains invalid JSON, rebuilding")
        return build_and_save(workspace)
      end

      unless data["version"] == FORMAT_VERSION && data["gemfiles"] == gemfile_digests(workspace.packages)
        Rwm.debug("graph: cached graph does not match the workspace's packages and Gemfiles, rebuilding")
        return build_and_save(workspace)
      end

      graph = new

      workspace.packages.each { |pkg| graph.add_package(pkg) }

      data["edges"]&.each do |name, deps|
        next unless graph.packages.key?(name)

        deps.each do |dep|
          if graph.packages.key?(dep)
            graph.add_edge(name, dep)
          else
            Rwm.debug("graph: skipping stale edge #{name} -> #{dep} (package removed)")
          end
        end
      end

      graph
    end

    def self.build_and_save(workspace)
      graph = build(workspace)
      graph.save(workspace.graph_path, workspace.root)
      graph
    end

    def self.gemfile_digests(packages)
      packages.to_h do |pkg|
        path = pkg.gemfile_path
        [pkg.name, File.exist?(path) ? Digest::SHA256.file(path).hexdigest : nil]
      end
    end

    # No lock: graph.json is only ever replaced whole (see #write_atomically).
    def self.read_cache(path)
      File.read(path)
    end

    private_class_method :build_and_save, :read_cache

    # Build graph from a workspace by parsing all Gemfiles. The digests are
    # taken before parsing, so a Gemfile that changes mid-build makes the saved
    # graph look stale rather than look current with old edges.
    def self.build(workspace)
      graph = new
      graph.gemfile_digests = gemfile_digests(workspace.packages)

      workspace.packages.each { |pkg| graph.add_package(pkg) }

      workspace.packages.each do |pkg|
        deps = GemfileParser.parse(pkg.gemfile_path, workspace.packages)
        deps.each { |dep| graph.add_edge(pkg.name, dep.name) }
      end

      graph
    end

    # Serialize to JSON for .rwm/graph.json
    def to_json_data(workspace_root: "")
      {
        "version" => FORMAT_VERSION,
        "generated_at" => Time.now.iso8601,
        "packages" => @packages.transform_values do |pkg|
          { "name" => pkg.name, "type" => pkg.type.to_s, "path" => pkg.relative_path(workspace_root) }
        end,
        "edges" => @edges.transform_values(&:sort),
        "gemfiles" => @gemfile_digests || self.class.gemfile_digests(@packages.values)
      }
    end

    def save(path, workspace_root)
      dir = File.dirname(path)
      FileUtils.mkdir_p(dir)
      write_atomically(path, JSON.pretty_generate(to_json_data(workspace_root: workspace_root)) + "\n")
    end

    def to_dot
      lines = []
      lines << "digraph rwm {"
      lines << "  rankdir=LR;"
      lines << "  node [shape=box];"

      @packages.each_value do |pkg|
        lines << "  \"#{pkg.name}\" [label=\"#{pkg.name} (#{pkg.type})\"];"
      end

      @edges.each do |from, deps|
        deps.each do |to|
          lines << "  \"#{from}\" -> \"#{to}\";"
        end
      end

      lines << "}"
      lines.join("\n") + "\n"
    end

    def to_mermaid
      lines = []
      lines << "graph LR"

      @packages.each_value do |pkg|
        lines << "  #{pkg.name}[\"#{pkg.name} (#{pkg.type})\"]"
      end

      @edges.each do |from, deps|
        deps.each do |to|
          lines << "  #{from} --> #{to}"
        end
      end

      lines.join("\n") + "\n"
    end

    private

    # Writes a temporary file beside graph.json and renames it into place.
    # The rename is atomic, so a reader sees the whole old file or the whole
    # new one, and no process waits on a lock that another could hold forever.
    def write_atomically(path, content)
      Tempfile.create([File.basename(path), ".tmp"], File.dirname(path)) do |tmp|
        tmp.write(content)
        tmp.close
        # Tempfile creates 0600; keep the mode a plain write would give, so a CI
        # step running as another user can still read the cache.
        File.chmod(0o666 & ~File.umask, tmp.path)
        File.rename(tmp.path, path)
      end
    end

    # Shortest path from `start` back to itself, staying inside `members`.
    def cycle_through(start, members)
      parent = {}
      queue = [start]

      until queue.empty?
        node = queue.shift
        dependencies(node).sort.each do |dep|
          if dep == start
            path = [node]
            path.unshift(parent[path.first]) while parent.key?(path.first)
            return path
          end
          next if !members.include?(dep) || parent.key?(dep)

          parent[dep] = node
          queue << dep
        end
      end
    end

    # TSort interface
    def tsort_each_node(&block)
      @packages.each_key(&block)
    end

    def tsort_each_child(node, &block)
      (@edges[node] || []).each(&block)
    end
  end
end
