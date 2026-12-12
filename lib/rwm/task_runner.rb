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

    # How long tasks get to exit after SIGTERM before they are killed.
    KILL_AFTER = 2

    # These stop the run, and rwm stops the tasks itself: needed when the signal
    # reaches rwm alone, which a terminal's signals do when tasks lead groups
    # of their own (no terminal), and which CI cancellations always do.
    STOP_SIGNALS = %w[INT TERM HUP QUIT].freeze

    attr_reader :results

    def initialize(graph, packages: nil, buffered: false, concurrency: Etc.nprocessors)
      raise ArgumentError, "concurrency must be 1 or greater (got #{concurrency})" if concurrency < 1

      @graph = graph
      @packages = packages || graph.packages.values
      @buffered = buffered
      @concurrency = concurrency
      @results = []
      @mutex = Mutex.new
      # package name => pid of its task
      @children = {}
      # Without a controlling terminal (CI) each task leads a process group of
      # its own, and stopping it signals the group, so what it started stops
      # too. With one, tasks stay in rwm's group: a process outside the
      # terminal's foreground group is stopped when it reads the terminal (an
      # ssh passphrase, a password), and the terminal's own signals (Ctrl+C,
      # Ctrl+Z, a hang-up) reach the whole group anyway; a signal sent to rwm
      # alone then reaches each task, not what it started.
      @grouped = !Subprocess.terminal?
      # every process group sent SIGTERM during a stop, killed after KILL_AFTER
      @signalled = []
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

    # Owns the signal traps and restores them on the way out, so nothing that
    # raises before they are installed can reset the caller's handlers.
    def schedule(package_names, &command_proc)
      pending = @packages.dup
      completed = Set.new
      skipped = Set.new
      running = {}
      @interrupted = false
      @suspended = false

      mutex = Mutex.new
      condition = ConditionVariable.new

      # Traps only signal: they cannot take a mutex. Stopping is SIGTERM now and
      # SIGKILL later for anything that ignores it (see #stop_children).
      interrupt = proc do
        @interrupted = true
        signal_children("TERM")
      end
      # Ctrl+Z: pause the tasks, then pause rwm itself; resume them together.
      # A task registered while suspended is stopped on registration.
      suspend = proc do
        @suspended = true
        signal_children("STOP")
        Process.kill("STOP", Process.pid)
      end
      resume = proc do
        @suspended = false
        signal_children("CONT")
      end
      previous_traps = {}
      STOP_SIGNALS.each { |sig| previous_traps[sig] = trap_unless_ignored(sig, interrupt) }
      previous_traps["TSTP"] = trap_unless_ignored("TSTP", suspend)
      previous_traps["CONT"] = Signal.trap("CONT", resume)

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

      if @interrupted
        stop_children(mutex.synchronize { running.values })
        raise Interrupt, "Interrupted"
      end

      @results
    ensure
      previous_traps&.each { |sig, handler| Signal.trap(sig, handler || "DEFAULT") }
    end

    # A signal that was ignored when rwm started (nohup ignores SIGHUP; a
    # background job in a non-interactive shell ignores SIGINT) stays ignored.
    def trap_unless_ignored(signal, handler)
      previous = Signal.trap(signal, handler)
      Signal.trap(signal, "IGNORE") if previous == "IGNORE"
      previous
    end

    # Waits up to KILL_AFTER seconds for stopped tasks, returning as soon as
    # their threads have finished and their process groups are empty, then
    # kills every group sent SIGTERM that still has a process in it. A group's
    # processes can outlive its worker thread (a helper that ignores SIGTERM
    # and closed the task's output), so this does not go by the threads. A
    # group gone and replaced under the same id by a new group within the
    # window would be hit, which needs a process id reused within KILL_AFTER.
    def stop_children(threads)
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + KILL_AFTER
      until threads.none?(&:alive?) && groups_gone?(stop_targets)
        break if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline

        sleep 0.05
      end
      return if threads.none?(&:alive?) && groups_gone?(stop_targets)

      kill_groups(stop_targets, "KILL")
      threads.each { |t| t.join(KILL_AFTER) }
    end

    def signal_children(signal)
      groups = @children.values
      @signalled.concat(groups) if signal == "TERM"
      kill_groups(groups, signal)
    end

    def kill_groups(groups, signal)
      groups.each do |pid|
        Process.kill(signal, target(pid))
      rescue Errno::ESRCH, Errno::EPERM
        nil
      end
    end

    def groups_gone?(groups)
      groups.none? do |pid|
        Process.kill(0, target(pid))
        true
      rescue Errno::ESRCH, Errno::EPERM
        false
      end
    end

    # A task's group when it leads one, else the task itself.
    def target(pid)
      @grouped ? -pid : pid
    end

    # What the stop waits on and kills: every group sent SIGTERM (a group
    # outlives its leader), or, for tasks in rwm's group, only the tasks not
    # reaped yet, as a reaped task's pid may belong to someone else by now.
    def stop_targets
      @grouped ? @signalled : @children.values
    end

    def ready?(pkg, run_set, completed)
      @graph.dependencies(pkg.name).each do |dep|
        next unless run_set.include?(dep)

        return false unless completed.include?(dep)
      end
      true
    end

    # Streams the task's output line by line as it arrives (unless buffered),
    # prefixed with the package name, and keeps it for the result. Output is
    # handled as bytes, so text in any encoding passes through untouched.
    #
    # It is reaped only after its output closes: until then it stays a zombie at
    # worst, which keeps its pid, and so the group id rwm signals when it leads
    # one, from being reused by an unrelated process.
    def run_single(pkg, &command_proc)
      cmd = command_proc.call(pkg)
      prefix = "[#{pkg.name}] ".b
      output = +"".b
      pid = status = out_read = out_write = err_read = err_write = nil
      Rwm.debug("running: #{cmd.join(' ')} in #{pkg.path}")

      out_read, out_write = IO.pipe
      err_read, err_write = IO.pipe
      pid = Process.spawn(Rwm.bundle_env(pkg.path), *cmd, chdir: pkg.path, pgroup: @grouped,
                          in: File::NULL, out: out_write, err: err_write)
      out_write.close
      err_write.close
      @children[pkg.name] = pid
      signal_children("TERM") if @interrupted
      if @suspended
        kill_groups([pid], "STOP")
        # a resume may have run between the check and the STOP
        kill_groups([pid], "CONT") unless @suspended
      end

      readers = [out_read, err_read].map { |io| Thread.new { pump(io, prefix, output) } }
      readers.each(&:join)
      _, status = Process.wait2(pid)
      output = Rwm.utf8(output)

      print_buffered_output(pkg.name, output, status.success?) if @buffered

      Result.new(
        package_name: pkg.name,
        task: cmd.join(" "),
        status: status.success? ? :passed : :failed,
        output: output
      )
    ensure
      @children.delete(pkg.name)
      [out_read, out_write, err_read, err_write].each { |io| io.close if io && !io.closed? }
      if pid && status.nil?
        # Something went wrong before the task was reaped. It may still be
        # running, and rwm is about to forget it, so stop it first.
        kill_groups([pid], "TERM")
        Process.detach(pid)
      end
    end

    # Never stops reading because printing failed: a task blocked on a full
    # pipe would never finish.
    def pump(io, prefix, output)
      io.binmode
      io.each_line do |line|
        text = prefix + line
        text << "\n" unless text.end_with?("\n")
        @mutex.synchronize do
          output << text
          print_line(text) unless @buffered
        end
      end
    rescue IOError
      nil
    end

    def print_line(text)
      $stdout.print(text)
    rescue SystemCallError, IOError
      nil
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
