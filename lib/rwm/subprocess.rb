# frozen_string_literal: true

module Rwm
  # Long-running children outside a task run (bundle install, rake bootstrap,
  # the task and cache probes) are recorded here, so that an interrupt stops
  # them even when the signal reached rwm alone, as with a CI cancellation or
  # a timeout wrapper.
  #
  # Without a controlling terminal (CI), each child leads a process group of
  # its own, and stopping it signals the group: whatever it started stops too.
  # With one, children stay in rwm's group: a process outside the terminal's
  # foreground group is stopped when it reads the terminal (an ssh passphrase
  # prompt during bundle install), and the terminal's own Ctrl+C reaches the
  # whole group anyway; a signal sent to rwm alone then reaches each child,
  # not what the child started. The other side of grouping: a SIGKILL sent to
  # rwm's process group, which rwm cannot pass on, no longer reaches the
  # children (GitHub Actions kills the whole process tree on a cancel). Task
  # runs have their own handling.
  module Subprocess
    # How long stopped children get after SIGTERM before they are killed.
    KILL_AFTER = 2

    # What capture3 returns, without starting anything, once rwm is stopping.
    STOPPED = Struct.new(:exitstatus) { def success? = false }.new(nil)

    class << self
      # A clean slate for a command (several run in one process under test).
      def reset
        @running = {}  # pid => true while capture3 waits on it
        @groups = {}   # pid => whether it leads a process group of its own
        @stopping = []
        @stopped = false
        @terminal = controlling_terminal?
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
        pid = Process.spawn(*cmd, **opts, pgroup: !@terminal, in: File::NULL, out: out_write, err: err_write)
        @groups[pid] = !@terminal
        @running[pid] = true
        stop([pid]) if @stopped # a stop that began while it was being started
        out_write.close
        err_write.close
        out = Thread.new { read_all(out_read) }
        err = Thread.new { read_all(err_read) }
        # Unrecorded before it is reaped: wait2 lets the kernel reap it the
        # moment it exits, and a recorded pid that was reaped could be signalled
        # after another process has taken it.
        output = [out.value, err.value]
        @running.delete(pid)
        _, status = wait(pid)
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
      # then kills what is left. A child that started just as the signal came
      # is picked up on any pass. The list is kept until the next command, so
      # nothing stopped here is signalled again.
      def finish_stopping
        @stopped = true
        deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + KILL_AFTER
        loop do
          stop(@running.keys)
          break if @stopping.none? { |pid| alive?(pid) }
          break if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline

          sleep 0.05
        end
        stop(@running.keys)
        signal(@stopping.select { |pid| alive?(pid) }, "KILL")
      end

      private

      def controlling_terminal?
        File.open("/dev/tty", "r").close
        true
      rescue SystemCallError
        false
      end

      # A child reaped elsewhere (finish_stopping, for one capture3 left) is
      # treated as stopped.
      def wait(pid)
        Process.wait2(pid)
      rescue Errno::ECHILD
        [pid, STOPPED]
      end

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
          Process.kill(name, group?(pid) ? -pid : pid)
        rescue Errno::ESRCH, Errno::EPERM
          nil
        end
      end

      # Whether the child, or its group, still has a process running, reaping
      # the child if it has exited (capture3 takes that as stopped). A child
      # that is gone is never probed by pid again: the pid may be someone
      # else's by now.
      def alive?(pid)
        group = group?(pid)
        begin
          return false if Process.waitpid(pid, Process::WNOHANG) && !group
        rescue Errno::ECHILD
          return false unless group
        end
        Process.kill(0, group ? -pid : pid)
        true
      rescue Errno::ESRCH, Errno::EPERM
        false
      end

      # Recorded after spawn returns; a signal can land before that.
      def group?(pid)
        @groups.fetch(pid, !@terminal)
      end
    end

    reset
  end
end
