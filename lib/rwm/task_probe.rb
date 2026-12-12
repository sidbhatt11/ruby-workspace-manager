# frozen_string_literal: true

require "etc"
require "open3"

module Rwm
  # Asks rake whether a directory's Rakefile defines a task. Uses -A because
  # plain -T lists only tasks with a description, and reads stdout because
  # rake -T exits 0 whether or not anything matches.
  module TaskProbe
    # true or false; nil when rake could not load the Rakefile, so the caller
    # can run the task and let the failure show.
    def self.task_defined?(dir, task)
      name = without_args(task)
      out, _, status = Open3.capture3(
        Rwm.bundle_env(dir), "bundle", "exec", "rake", "-s", "-AT", "\\A#{Regexp.escape(name)}\\z",
        chdir: dir
      )
      return nil unless status.success?

      Rwm.utf8(out).each_line.any? do |line|
        word, listed = line.split
        word == "rake" && listed && without_args(listed) == name
      end
    end

    # "seed[10]" on the command line, "seed[count]" in rake's listing.
    def self.without_args(task)
      task.sub(/\[.*\]\z/, "")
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
      workers.each(&:join)

      packages.to_h { |pkg| [pkg.name, answers[pkg.name]] }
    end
  end
end
