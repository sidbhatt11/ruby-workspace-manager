# frozen_string_literal: true

require "etc"
require "open3"

module Rwm
  # Asks rake whether a directory's Rakefile defines a task. The Rakefile is
  # loaded and the name resolved through rake itself, so undescribed tasks,
  # namespaced tasks, file tasks and rule matches all count, but a path that
  # merely exists does not: `rake spec` with a spec/ directory and no task
  # silently succeeds, and rwm must not report that as a pass.
  module TaskProbe
    SCRIPT = <<~'RUBY'
      require "rake"
      app = Rake.application
      app.init("rake", [])
      app.load_rakefile
      name = ARGV.fetch(0)
      found = !!(app.lookup(name) || app.enhance_with_matching_rule(name))
      $stdout.write("\nRWM_TASK_PROBE=#{found}\n")
    RUBY

    MARKER = "RWM_TASK_PROBE="

    # true or false; nil when there is no answer (the Rakefile failed to load,
    # bundler could not start), so the caller can run the task and let the
    # failure show.
    def self.task_defined?(dir, task)
      out, _, status = Subprocess.capture3(
        Rwm.bundle_env(dir), "bundle", "exec", "ruby", "-e", SCRIPT, "--", without_args(task),
        chdir: dir
      )
      return nil unless status.success?

      # Read as bytes, so nothing the Rakefile prints can confuse or break it.
      marker = out.b.split("\n").reverse.find { |line| line.start_with?(MARKER) }
      { "true" => true, "false" => false }[marker&.delete_prefix(MARKER)]
    rescue StandardError => e
      Rwm.debug("task probe in #{dir}: #{e.class}: #{e.message}")
      nil
    end

    # "seed[10]" on the command line names the task "seed".
    def self.without_args(task)
      open = task.index("[")
      open && task.end_with?("]") ? task[0...open] : task
    end

    # Probes packages in parallel; returns { package name => answer }.
    def self.task_defined_in(packages, task)
      queue = Queue.new
      packages.each { |pkg| queue << pkg }
      queue.close
      answers = {}
      mutex = Mutex.new

      workers = [Etc.nprocessors, packages.size].min.times.map do
        Thread.new do
          while (pkg = queue.pop)
            answer = task_defined?(pkg.path, task)
            mutex.synchronize { answers[pkg.name] = answer }
          end
        end
      end
      Subprocess.join_workers(workers)

      packages.to_h { |pkg| [pkg.name, answers[pkg.name]] }
    end
  end
end
