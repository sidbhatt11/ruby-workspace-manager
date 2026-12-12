# frozen_string_literal: true

module Rwm
  # Long-running children outside a task run (bundle install, rake bootstrap,
  # the task and cache probes) start in a process group of their own and are
  # recorded here, so that an interrupt stops them and whatever they started,
  # even when the signal reached rwm alone: a CI cancellation, a timeout
  # wrapper, or Ctrl+C, which does not reach a child outside the terminal's
  # foreground group. Task runs have their own handling (TaskRunner).
  module Subprocess
    # How long stopped children get after SIGTERM before they are killed.
    KILL_AFTER = 2

    @running = {}
    @stopping = []

    class << self
      # Like Open3.capture3: [stdout, stderr, status]. Process.spawn rather
      # than Open3.popen3, whose block waits for the child on the way out, so
      # an interrupt would wait on a child that ignores SIGTERM.
      def capture3(*cmd, **opts)
        out_read = out_write = err_read = err_write = pid = nil
        out_read, out_write = IO.pipe
        err_read, err_write = IO.pipe
        pid = Process.spawn(*cmd, **opts, pgroup: true, in: File::NULL, out: out_write, err: err_write)
        @running[pid] = true
        out_write.close
        err_write.close
        out = Thread.new { read_all(out_read) }
        err = Thread.new { read_all(err_read) }
        _, status = Process.wait2(pid)
        [out.value, err.value, status]
      ensure
        @running.delete(pid) if pid
        [out_read, out_write, err_read, err_write].each { |io| io.close if io && !io.closed? }
      end

      # From a signal trap, which may not take a lock: only signals.
      def terminate_all
        @stopping.concat(@running.keys)
        signal(@stopping, "TERM")
      end

      # After an interrupt: reaps the stopped children, gives their groups up
      # to KILL_AFTER seconds to empty, then kills what is left.
      def finish_stopping
        return if @stopping.empty?

        deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + KILL_AFTER
        until @stopping.none? { |pgid| alive?(pgid) }
          break if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline

          sleep 0.05
        end
        signal(@stopping.select { |pgid| alive?(pgid) }, "KILL")
        @stopping.clear
      end

      private

      def read_all(io)
        io.read
      rescue IOError
        ""
      end

      def signal(groups, name)
        groups.each do |pgid|
          Process.kill(name, -pgid)
        rescue Errno::ESRCH, Errno::EPERM
          nil
        end
      end

      # Whether the group still has a process in it, reaping its leader first:
      # an unreaped leader would count as one.
      def alive?(pgid)
        begin
          Process.waitpid(pgid, Process::WNOHANG)
        rescue Errno::ECHILD
          nil
        end
        Process.kill(0, -pgid)
        true
      rescue Errno::ESRCH, Errno::EPERM
        false
      end
    end
  end
end
