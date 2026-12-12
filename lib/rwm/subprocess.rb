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
  # that ignores SIGTERM keeps running, and so, rarely, does one started just
  # before the stop, as Ruby itself (bundle, rake) can miss a SIGTERM in its
  # first milliseconds. Task runs have their own handling (TaskRunner).
  module Subprocess
    # What capture3 returns, without starting anything, once rwm is stopping.
    STOPPED = Struct.new(:exitstatus) { def success? = false }.new(nil)

    class << self
      # A clean slate for a command (several run in one process under test).
      def reset
        @stopped = false
        @main_spawning = false
        @interrupt_pending = false
        @terminal = controlling_terminal?
      end

      def stopping?
        @stopped
      end

      # Whether rwm has a controlling terminal, which decides whether its
      # children (and tasks, TaskRunner) lead process groups of their own.
      def terminal?
        @terminal
      end

      # Like Open3.capture3: [stdout, stderr, status]. Process.spawn rather
      # than Open3.popen3, whose block waits for the child on the way out, so
      # an interrupt would wait on a child that ignores SIGTERM.
      def capture3(*cmd, **opts)
        return ["", "", STOPPED] if @stopped

        out_read = out_write = err_read = err_write = pid = status = nil
        signalled = false
        group = !@terminal
        out_read, out_write = IO.pipe
        err_read, err_write = IO.pipe
        # On the main thread the trap holds back its Interrupt until the pid is
        # stored (interrupt_now?); Thread.handle_interrupt does not hold back
        # trap code, so the child would otherwise be left unknown.
        main = Thread.current == Thread.main
        @main_spawning = true if main
        begin
          pid = Process.spawn(*cmd, **opts, pgroup: group, in: File::NULL, out: out_write, err: err_write)
        ensure
          if main
            @main_spawning = false
            if @interrupt_pending
              @interrupt_pending = false
              raise Interrupt # the ensure below stops the child, if spawn made one
            end
          end
        end
        if @stopped # a stop that began while it was being started, on a worker
          terminate(pid, group)
          signalled = true
        end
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
        stop_left_child(pid, group) if pid && status.nil? && !signalled
        [out_read, out_write, err_read, err_write].each { |io| io.close if io && !io.closed? }
      end

      # Joins threads that call capture3. If the caller is interrupted, the
      # threads are killed and joined first, so each one's ensure has sent its
      # child SIGTERM before the interrupt goes on.
      def join_workers(threads)
        threads.each(&:join)
      ensure
        threads.each(&:kill)
        interrupted = nil
        threads.each do |thread|
          thread.join
        rescue Interrupt => e
          # The trap's Interrupt, raised in this join: keep it, and keep
          # joining this thread if it still runs.
          interrupted ||= e
          retry if thread.alive?
        rescue Exception # rubocop:disable Lint/RescueException
          nil # a worker's own error; whatever is unwinding the caller goes on
        end
        raise interrupted if interrupted
      end

      # From a signal trap: marks rwm as stopping. True the first time, so the
      # caller raises Interrupt once.
      def stop
        first = !@stopped
        @stopped = true
        first
      end

      # From the trap, after stop: whether to raise Interrupt now. Not while
      # the main thread is creating a child and storing its pid; capture3
      # raises it there once the pid is stored.
      def interrupt_now?
        return true unless @main_spawning

        @interrupt_pending = true
        false
      end

      private

      def controlling_terminal?
        File.open("/dev/tty", "r").close
        true
      rescue SystemCallError
        false
      end

      # A child capture3 left without reaping, checked with waitpid, which only
      # ever answers for rwm's own children. Still running: signal it (its
      # group without a terminal). Reaped just now: without a terminal its
      # group may still hold what it started, so signal the group. Reaped
      # before (an interrupt between wait2 reaping it and status being set):
      # left alone, its pid may be taken.
      #
      # Accepted, as for tasks (TaskRunner): signalling a group just reaped
      # here could reach a new group only if its id were reused within those
      # microseconds, which takes the pid counter wrapping round.
      def stop_left_child(pid, group)
        reaped = Process.waitpid(pid, Process::WNOHANG)
        terminate(pid, group) if reaped.nil? || group
      rescue Errno::ECHILD
        nil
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
