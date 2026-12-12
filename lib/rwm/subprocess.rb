# frozen_string_literal: true

module Rwm
  # Long-running children outside a task run (bundle install, rake bootstrap,
  # the task and cache probes) are recorded here, so that an interrupt stops
  # them even when the signal reached rwm alone, as with a CI cancellation or
  # a timeout wrapper. They stay in rwm's process group: a child moved out of
  # the terminal's foreground group is stopped when it reads the terminal (an
  # ssh passphrase prompt during bundle install), and in the group the
  # terminal's own Ctrl+C reaches them directly. The cost: a signal sent to
  # rwm alone reaches each child, not the processes the child started. Task
  # runs have their own handling (TaskRunner).
  module Subprocess
    # How long stopped children get after SIGTERM before they are killed.
    KILL_AFTER = 2

    # What capture3 returns, without starting anything, once rwm is stopping.
    STOPPED = Struct.new(:exitstatus) { def success? = false }.new(nil)

    @running = {}
    @stopping = []
    @stopped = false

    class << self
      # A clean slate for a command (several run in one process under test).
      def reset
        @running = {}
        @stopping = []
        @stopped = false
      end

      # Like Open3.capture3: [stdout, stderr, status]. Process.spawn rather
      # than Open3.popen3, whose block waits for the child on the way out, so
      # an interrupt would wait on a child that ignores SIGTERM. A child left
      # unreaped on the way out (an interrupt, or the thread being killed as
      # rwm exits) is sent SIGTERM and left for finish_stopping.
      def capture3(*cmd, **opts)
        return ["", "", STOPPED] if @stopped

        out_read = out_write = err_read = err_write = pid = status = nil
        out_read, out_write = IO.pipe
        err_read, err_write = IO.pipe
        pid = Process.spawn(*cmd, **opts, in: File::NULL, out: out_write, err: err_write)
        @running[pid] = true
        out_write.close
        err_write.close
        out = Thread.new { read_all(out_read) }
        err = Thread.new { read_all(err_read) }
        # Reaped only once its output closes: until then it stays a zombie at
        # worst, which keeps its pid from being reused while it is recorded.
        output = [out.value, err.value]
        _, status = Process.wait2(pid)
        [*output, status]
      ensure
        if pid
          @running.delete(pid)
          stop([pid]) unless status
        end
        [out_read, out_write, err_read, err_write].each { |io| io.close if io && !io.closed? }
      end

      # From a signal trap, which may not take a lock: only signals. True the
      # first time, so the caller raises Interrupt once; a second signal while
      # rwm is already stopping only signals again.
      def terminate_all
        first = !@stopped
        @stopped = true
        stop(@running.keys)
        first
      end

      # After an interrupt: gives the stopped children up to KILL_AFTER seconds,
      # reaping them as they exit, then kills what is left. The list is kept
      # until the next command, so nothing stopped here is signalled again.
      def finish_stopping
        @stopped = true
        stop(@running.keys)
        return if @stopping.empty?

        deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + KILL_AFTER
        until @stopping.none? { |pid| alive?(pid) }
          break if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline

          sleep 0.05
        end
        signal(@stopping.select { |pid| alive?(pid) }, "KILL")
      end

      private

      # Each pid once: one already stopping may have been reaped since.
      def stop(pids)
        fresh = pids - @stopping
        @stopping.concat(fresh)
        signal(fresh, "TERM")
      end

      def read_all(io)
        io.read
      rescue IOError
        ""
      end

      def signal(pids, name)
        pids.each do |pid|
          Process.kill(name, pid)
        rescue Errno::ESRCH, Errno::EPERM
          nil
        end
      end

      # Whether the child still runs, reaping it if it has exited; one this
      # process cannot reap (another thread's wait2 got it) counts as gone.
      def alive?(pid)
        Process.waitpid(pid, Process::WNOHANG).nil?
      rescue Errno::ECHILD
        false
      end
    end
  end
end
