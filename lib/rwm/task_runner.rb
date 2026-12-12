# frozen_string_literal: true

require "open3"
require "etc"

module Rwm
  class TaskRunner
    Result = Struct.new(:package_name, :task, :status, :output, keyword_init: true) do
      def passed? = status == :passed
      def failed? = status == :failed
      def skipped? = status == :skipped
      def dep_skipped? = status == :dep_skipped
      def errored? = status == :errored
      def success? = passed? || skipped?
    end

    attr_reader :results

    def initialize(graph, packages: nil, buffered: false, concurrency: Etc.nprocessors)
      raise ArgumentError, "concurrency must be 1 or greater (got #{concurrency})" if concurrency < 1

      @graph = graph
      @packages = packages || graph.packages.values
      @buffered = buffered
      @concurrency = concurrency
      @results = []
      @mutex = Mutex.new
    end

    # Run a shell command in each package using DAG scheduling.
    # Starts each package as soon as its dependencies complete.
    # The command_proc receives a Package and returns [command, args] array.
    def run_command(&command_proc)
      package_names = @packages.map(&:name).to_set

      # A cycle among the packages to run can never be scheduled. Refuse before
      # anything starts, naming only those cycles; one elsewhere in the
      # workspace does not matter here.
      cycles = @graph.subgraph(package_names).cycles
      raise CycleError, cycles unless cycles.empty?

      schedule(package_names, &command_proc)
    end

    # Run a rake task in each package
    def run_task(task)
      run_command do |pkg|
        ["bundle", "exec", "rake", task]
      end
    end

    def success?
      @results.none? { |r| r.failed? || r.errored? }
    end

    def failed_results
      @results.select { |r| r.failed? || r.errored? }
    end

    private

    # Owns the INT trap and restores it on the way out, so nothing that raises
    # before the trap is installed can reset the caller's handler.
    def schedule(package_names, &command_proc)
      pending = @packages.dup
      completed = Set.new
      skipped = Set.new
      running = {}
      @interrupted = false

      mutex = Mutex.new
      condition = ConditionVariable.new

      previous_trap = Signal.trap("INT") do
        @interrupted = true
        # Cannot use mutex inside trap context — just kill threads directly.
        # Thread#kill is safe to call from trap context.
        running.each_value { |t| t.kill rescue nil }
      end

      done = false
      until done
        break if @interrupted

        mutex.synchronize do
          if pending.empty? && running.empty?
            done = true
            next
          end

          ready = pending.select { |pkg| ready?(pkg, package_names, completed) }
          started = 0

          ready.each do |pkg|
            break if running.size >= @concurrency
            break if @interrupted

            pending.delete(pkg)
            started += 1
            running[pkg.name] = Thread.new do
              begin
                result = run_single(pkg, &command_proc)
              rescue IOError
                # Thread killed during I/O (Ctrl+C) — suppress noise
                next
              rescue => e
                result = Result.new(
                  package_name: pkg.name, task: "error",
                  status: :errored, output: "Error: #{e.class}: #{e.message}"
                )
              ensure
                next unless result # thread was killed before completing

                mutex.synchronize do
                  @results << result
                  running.delete(pkg.name)
                  if result.success?
                    completed << pkg.name
                  else
                    skip_names = @graph.transitive_dependents(pkg.name)
                                       .select { |n| package_names.include?(n) }
                    skip_names.each do |name|
                      skip_pkg = pending.find { |p| p.name == name }
                      if skip_pkg
                        pending.delete(skip_pkg)
                        skipped << name
                        @results << Result.new(
                          package_name: name, task: "skipped",
                          status: :dep_skipped, output: "Skipped due to failed dependency: #{pkg.name}"
                        )
                      end
                    end
                  end
                  condition.broadcast
                end
              end
            end
          end

          if running.any? && started.zero?
            condition.wait(mutex)
          elsif running.empty? && started.zero? && !@interrupted
            # Packages are left, none is running and none can start: they are
            # waiting on each other.
            raise CycleError, @graph.subgraph(package_names).cycles
          end
        end
      end

      raise Interrupt, "Interrupted by Ctrl+C" if @interrupted

      @results
    ensure
      Signal.trap("INT", previous_trap || "DEFAULT")
    end

    def ready?(pkg, run_set, completed)
      @graph.dependencies(pkg.name).each do |dep|
        next unless run_set.include?(dep)

        return false unless completed.include?(dep)
      end
      true
    end

    def run_single(pkg, &command_proc)
      cmd = command_proc.call(pkg)
      prefix = "[#{pkg.name}]"
      Rwm.debug("running: #{cmd.join(' ')} in #{pkg.path}")

      stdout, stderr, status = Open3.capture3(Rwm.bundle_env(pkg.path), *cmd, chdir: pkg.path)
      output = format_output(prefix, stdout, stderr)

      if @buffered
        print_buffered_output(pkg.name, output, status.success?)
      else
        print_output(output)
      end

      Result.new(
        package_name: pkg.name,
        task: cmd.join(" "),
        status: status.success? ? :passed : :failed,
        output: output
      )
    end

    def format_output(prefix, stdout, stderr)
      lines = []
      stdout.each_line { |line| lines << "#{prefix} #{line}" }
      stderr.each_line { |line| lines << "#{prefix} #{line}" }
      lines.join
    end

    def print_output(output)
      @mutex.synchronize do
        $stdout.print(output) unless output.empty?
      end
    end

    def print_buffered_output(name, output, success)
      @mutex.synchronize do
        stream = success ? $stdout : $stderr
        stream.puts "==> [#{name}]"
        stream.print(output) unless output.empty?
        stream.puts
      end
    end
  end
end
