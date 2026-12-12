# frozen_string_literal: true

require "optparse"

module Rwm
  module Commands
    class Run
      def initialize(argv)
        @argv = argv
        @affected_only = false
        @committed_only = false
        @no_cache = false
        @buffered = false
        @concurrency = nil
        @dry_run = false
        @base_branch = nil
        parse_options
      end

      def run
        task = @argv.shift

        unless task
          $stderr.puts "Usage: rwm run <task> [<package>...] [--affected] [--base REF] [--dry-run] [--no-cache] [--buffered] [--concurrency N]"
          return 1
        end

        package_names = @argv.dup.uniq
        @argv.clear

        if package_names.any? && @affected_only
          $stderr.puts "Error: --affected and explicit package names are mutually exclusive."
          return 1
        end

        workspace = Workspace.find
        graph = DependencyGraph.load(workspace)

        packages = if package_names.any?
                     package_names.map { |name| workspace.find_package(name) }
                   elsif @affected_only
                     detector = AffectedDetector.new(workspace, graph, committed_only: @committed_only, base_branch: @base_branch)
                     affected = detector.affected_packages
                     if affected.empty?
                       puts "No affected packages. Nothing to run."
                       return 0
                     end
                     puts "Running on #{affected.size} affected package(s)..."
                     affected
                   else
                     workspace.packages
                   end

        if packages.empty?
          puts "No packages found."
          return 0
        end

        # Filter to packages with a Rakefile (skip those without one entirely)
        runnable = packages.select(&:has_rakefile?)
        if runnable.empty?
          puts "No packages with a Rakefile found."
          return 0
        end

        Rwm.debug("run: #{runnable.size} package(s) with Rakefiles")

        # Auto-detect cacheable tasks unless --no-cache. A package declared
        # cacheable for the task defines it, so cache hits need no probe below.
        cache = TaskCache.new(workspace, graph) unless @no_cache
        cached = []
        if cache
          cache.preload_declarations(runnable)
          cacheable, not_cacheable = runnable.partition { |pkg| cache.cacheable?(pkg, task) }
          cached, uncached = cacheable.partition { |pkg| cache.cached?(pkg, task) }
          cached.each { |pkg| puts "[#{pkg.name}] cached" }
          runnable = uncached + not_cacheable
        end

        if runnable.empty?
          puts "All packages cached. Nothing to run."
          return 0
        end

        # Ask rake up front which packages define the task, so a failing task
        # is never mistaken for a missing one.
        defined = TaskProbe.task_defined_in(runnable, task)
        no_task, runnable = runnable.partition { |pkg| defined[pkg.name] == false }
        if runnable.empty?
          return report_task_missing(task, workspace, packages) if cached.empty?

          puts "Every package that defines `#{task}` is cached. Nothing to run."
          return 0
        end

        no_task_results = no_task.map do |pkg|
          TaskRunner::Result.new(package_name: pkg.name, task: task, status: :skipped, output: "")
        end

        if @dry_run
          puts "Dry run: would run `rake #{task}` on #{runnable.size} package(s):"
          runnable.each { |pkg| puts "  #{pkg.name}" }
          return 0
        end

        puts "Running `rake #{task}` across #{runnable.size} package(s)..."
        puts

        runner_opts = { packages: runnable, buffered: @buffered }
        runner_opts[:concurrency] = @concurrency if @concurrency
        runner = TaskRunner.new(graph, **runner_opts)
        runner.run_task(task)

        # Store cache for successful cacheable packages
        if cache
          runner.results.each do |result|
            next unless result.passed?

            pkg = workspace.find_package(result.package_name)
            cache.store(pkg, task) if cache.cacheable?(pkg, task)
          end
        end

        results = runner.results + no_task_results
        passed = results.count(&:passed?)
        failed_results = results.select { |r| r.failed? || r.errored? }
        dep_failed = results.count(&:dep_skipped?)

        total = results.size
        parts = []
        parts << "#{passed} passed" unless passed.zero?
        parts << "#{failed_results.size} failed" unless failed_results.empty?
        parts << "#{dep_failed} skipped (dep failed)" unless dep_failed.zero?
        parts << "#{no_task_results.size} skipped (no task)" unless no_task_results.empty?

        puts
        puts "#{total} package(s): #{parts.join(", ")}."

        passed_results = results.select(&:passed?)
        dep_skipped_results = results.select(&:dep_skipped?)
        Rwm.debug("passed: #{passed_results.map(&:package_name).join(", ")}") unless passed_results.empty?
        Rwm.debug("skipped (no matching task): #{no_task_results.map(&:package_name).join(", ")}") unless no_task_results.empty?
        Rwm.debug("skipped (dep failed): #{dep_skipped_results.map(&:package_name).join(", ")}") unless dep_skipped_results.empty?

        if failed_results.empty?
          0
        else
          $stderr.puts "Failed:"
          failed_results.each { |r| $stderr.puts "  - #{r.package_name}" }
          1
        end
      end

      private

      # No package to run defines the task. If another package in the workspace
      # does, the selection simply has nothing to do; if none does, it is almost
      # certainly a typo, and exiting 0 would turn a CI step green.
      def report_task_missing(task, workspace, selected)
        others = workspace.packages.select(&:has_rakefile?) - selected
        if TaskProbe.task_defined_in(others, task).value?(true)
          puts "No selected package defines `#{task}`. Nothing to run."
          return 0
        end

        $stderr.puts "Error: rake task '#{task}' is not defined in any package."
        1
      end

      def parse_options
        parser = OptionParser.new do |opts|
          opts.on("--affected", "Only run on affected packages") do
            @affected_only = true
          end
          opts.on("--committed", "Only consider committed changes (with --affected)") do
            @committed_only = true
          end
          opts.on("--base REF", "Compare against REF instead of auto-detected base branch (with --affected)") do |ref|
            @base_branch = ref
          end
          opts.on("--dry-run", "Show what would run without executing") do
            @dry_run = true
          end
          opts.on("--no-cache", "Bypass task caching even for cacheable tasks") do
            @no_cache = true
          end
          opts.on("--buffered", "Buffer output per-package and print on completion") do
            @buffered = true
          end
          opts.on("--concurrency N", Integer, "Max parallel workers (default: processor count)") do |n|
            @concurrency = n
          end
        end

        parser.parse!(@argv)

        if @concurrency && @concurrency < 1
          raise Rwm::Error, "--concurrency must be 1 or greater (got #{@concurrency})"
        end
      end
    end
  end
end
