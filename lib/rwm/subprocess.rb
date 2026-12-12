# frozen_string_literal: true

module Rwm
  # Long-running children outside a task run (bundle install, rake bootstrap,
  # the task and cache probes) go through capture3, so that an interrupt sends
  # them SIGTERM even when the signal reached rwm alone, as with a CI
  # cancellation or a timeout wrapper.
  #
  # Without a controlling terminal (CI), each child leads a process group of
  # its own and the group is signalled, so whatever it started stops too. With
  # one, children stay in rwm's group: a process outside the terminal's
  # foreground group is stopped when it reads the terminal (an ssh passphrase
  # prompt during bundle install), and the terminal's own Ctrl+C reaches the
  # whole group anyway; a signal sent to rwm alone then reaches each child, not
  # what the child started. Without a terminal, a SIGKILL sent to rwm's process
  # group, which rwm cannot pass on, does not reach the children.
  #
  # The signal trap only marks rwm as stopping. Each child is signalled by the
  # capture3 that started it, from its ensure, which runs when the interrupt
  # unwinds the main thread, or for a worker thread when its pool is killed on
  # the way out (join_workers). That thread is the only one that reaps the
  # child, and it checks before signalling, so the pid, and the group it leads,
  # cannot belong to anyone else yet. There is no SIGKILL afterwards: a child
  # that ignores SIGTERM keeps running. Task runs have their own handling
  # (TaskRunner).
  module Subprocess
    # What capture3 returns, without starting anything, once rwm is stopping.
    STOPPED = Struct.new(:exitstatus) { def success? = false }.new(nil)

    class << self
      # A clean slate for a command (several run in one process under test).
      def reset
        @stopped = false
        @terminal = controlling_terminal?
      end

      def stopping?
        @stopped
      end

      # Like Open3.capture3: [stdout, stderr, status]. Process.spawn rather
      # than Open3.popen3, whose block waits for the child on the way out, so
      # an interrupt would wait on a child that ignores SIGTERM.
      def capture3(*cmd, **opts)
        return ["", "", STOPPED] if @stopped

        out_read = out_write = err_read = err_write = pid = status = nil
        group = !@terminal
        out_read, out_write = IO.pipe
        err_read, err_write = IO.pipe
        # Stored before the thread can be interrupted, so the ensure knows it.
        Thread.handle_interrupt(Object => :never) do
          pid = Process.spawn(*cmd, **opts, pgroup: group, in: File::NULL, out: out_write, err: err_write)
        end
        terminate(pid, group) if @stopped # a stop that began while it was being started
        out_write.close
        err_write.close
        out = Thread.new { read_all(out_read) }
        err = Thread.new { read_all(err_read) }
        output = [out.value, err.value]
        _, status = Process.wait2(pid)
        [*output, status]
      ensure
        # Left unreaped (an interrupt, or the thread killed as rwm exits):
        # stop it, unless it turns out to have exited after all.
        terminate(pid, group) if pid && status.nil? && unreaped?(pid)
        [out_read, out_write, err_read, err_write].each { |io| io.close if io && !io.closed? }
      end

      # Joins threads that call capture3. If the caller is interrupted, the
      # threads are killed and joined first, so each one's ensure has sent its
      # child SIGTERM before the interrupt goes on.
      def join_workers(threads)
        threads.each(&:join)
      ensure
        threads.each(&:kill).each(&:join)
      end

      # From a signal trap: marks rwm as stopping. True the first time, so the
      # caller raises Interrupt once.
      def stop
        first = !@stopped
        @stopped = true
        first
      end

      private

      def controlling_terminal?
        File.open("/dev/tty", "r").close
        true
      rescue SystemCallError
        false
      end

      # Reaps the child if it has exited; true only if it is still running.
      def unreaped?(pid)
        Process.waitpid(pid, Process::WNOHANG).nil?
      rescue Errno::ECHILD
        false
      end

      def terminate(pid, group)
        Process.kill("TERM", group ? -pid : pid)
      rescue Errno::ESRCH, Errno::EPERM
        nil
      end

      def read_all(io)
        io.read
      rescue IOError
        ""
      end
    end

    reset
  end
end
