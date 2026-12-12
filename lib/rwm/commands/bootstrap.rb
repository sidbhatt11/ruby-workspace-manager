# frozen_string_literal: true

require "open3"

module Rwm
  module Commands
    class Bootstrap
      def initialize(argv)
        @argv = argv
        @package_names = argv.dup.uniq
      end

      def run
        workspace = Workspace.find

        bootstrap_root(workspace)
        setup_hooks(workspace)

        graph = DependencyGraph.build(workspace)
        bootstrap_packages(workspace, graph)
        save_graph(workspace, graph)
        validate_conventions(workspace, graph)
        update_vscode_workspace(workspace)

        puts
        puts "Bootstrap complete!"
        0
      end

      private

      def bootstrap_root(workspace)
        puts "==> Bootstrapping workspace root..."
        run_bundle_install(workspace.root)
        run_rake_bootstrap(workspace.root)
      end

      def setup_hooks(workspace)
        if File.exist?(File.join(workspace.root, ".overcommit.yml"))
          puts "==> Setting up overcommit..."

          overcommit = Overcommit.new(workspace.root)
          if overcommit.setup
            puts "  Overcommit configured."
          elsif overcommit.replaced_hooks.any?
            $stderr.puts "  Warning: something other than Overcommit replaced its #{overcommit.replaced_hooks.join(" and ")} " \
                         "hook, so rwm's hooks will not run."
            $stderr.puts "  Reinstalling would approve .overcommit.yml as it stands. Review it, then run: " \
                         "bundle exec overcommit --install"
          else
            $stderr.puts "  Warning: Could not install overcommit hooks."
            $stderr.puts "  Run `overcommit --install` manually after installing the overcommit gem."
            puts "  Hooks added to .overcommit.yml (they activate once overcommit is installed)."
          end
          if overcommit.changed_config
            puts "  rwm added its hooks to .overcommit.yml. Overcommit runs no hooks until the change is signed."
            puts "  Review .overcommit.yml, then run (each lists what it approves):"
            Overcommit::SIGN_COMMANDS.each { |command| puts "    #{command}" }
          end
        else
          puts "==> Installing git hooks..."
          hooks = GitHooks.new(workspace.root)
          if hooks.setup
            puts "  Git hooks installed."
          else
            $stderr.puts "  Warning: Could not install git hooks (no .git directory found)."
          end
        end
      end

      def bootstrap_packages(workspace, graph)
        packages = if @package_names.any?
                     # Validate all names, then expand to include transitive deps
                     @package_names.each { |name| workspace.find_package(name) }
                     all_names = Set.new(@package_names)
                     @package_names.each do |name|
                       graph.transitive_dependencies(name).each { |dep| all_names << dep }
                     end
                     all_names.map { |name| workspace.find_package(name) }
                   else
                     workspace.packages
                   end

        if packages.empty?
          puts "==> No packages found. Skipping package bootstrap."
          return
        end

        # Step 1: bundle install in all packages (parallel by execution level)
        dep_count = packages.size - (@package_names.any? ? @package_names.uniq.size : 0)
        label = if @package_names.any? && dep_count > 0
                  "==> Installing gems in #{packages.size} package(s) (#{@package_names.join(", ")} + #{dep_count} dependencies)..."
                else
                  "==> Installing gems in #{packages.size} package(s)..."
                end
        puts label
        install_runner = TaskRunner.new(graph, packages: packages)
        install_runner.run_command do |pkg|
          ["bundle", "install"]
        end

        unless install_runner.success?
          failed = install_runner.failed_results
          raise BootstrapError, "bundle install failed in: #{failed.map(&:package_name).join(", ")}"
        end

        # Step 2: rake bootstrap in all packages (parallel by execution level)
        bootstrappable = packages.select(&:has_rakefile?)
        defined = TaskProbe.task_defined_in(bootstrappable, "bootstrap")
        bootstrappable.reject! { |pkg| defined[pkg.name] == false }
        unless bootstrappable.empty?
          puts
          puts "==> Running bootstrap tasks in #{bootstrappable.size} package(s)..."
          bootstrap_runner = TaskRunner.new(graph, packages: bootstrappable)
          bootstrap_runner.run_command do |pkg|
            ["bundle", "exec", "rake", "bootstrap"]
          end

          unless bootstrap_runner.success?
            failed = bootstrap_runner.failed_results
            raise BootstrapError, "rake bootstrap failed in: #{failed.map(&:package_name).join(", ")}"
          end
        end
      end

      def save_graph(workspace, graph)
        puts
        puts "==> Saving dependency graph..."
        graph.save(workspace.graph_path, workspace.root)
        puts "  Graph saved to .rwm/graph.json (#{graph.packages.size} packages, #{graph.edges.values.flatten.size} edges)"
      end

      def validate_conventions(_workspace, graph)
        puts "==> Validating conventions..."
        checker = ConventionChecker.new(graph)
        violations = checker.check

        if violations.empty?
          puts "  All conventions passed."
        else
          $stderr.puts "Convention violations found:"
          violations.each { |v| $stderr.puts "  - #{v}" }
        end
      end

      def update_vscode_workspace(workspace)
        vscode = VscodeWorkspace.new(workspace.root)
        return unless File.exist?(vscode.file_path)

        vscode.generate(workspace.packages)
      end

      def run_bundle_install(dir)
        return unless File.exist?(File.join(dir, "Gemfile"))

        puts "  bundle install..."
        _, _, status = Subprocess.capture3(Rwm.bundle_env(dir), "bundle", "install", chdir: dir)
        unless status.success?
          raise BootstrapError, "bundle install failed in #{dir}"
        end
      end

      def run_rake_bootstrap(dir)
        return unless File.exist?(File.join(dir, "Rakefile"))
        # Without a Gemfile there is no bundle to run rake in, and
        # run_bundle_install skips this root the same way.
        return unless File.exist?(File.join(dir, "Gemfile"))

        # A Rakefile that rake cannot load (nil) still runs, so its error surfaces.
        return if TaskProbe.task_defined?(dir, "bootstrap") == false

        puts "  rake bootstrap..."
        _, _, status = Subprocess.capture3(Rwm.bundle_env(dir), "bundle", "exec", "rake", "bootstrap", chdir: dir)
        unless status.success?
          raise BootstrapError, "rake bootstrap failed in #{dir}"
        end
      end
    end
  end
end
