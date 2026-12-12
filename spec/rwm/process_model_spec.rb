# frozen_string_literal: true

require "spec_helper"
require "timeout"

RSpec.describe "Running task processes" do
  def wait_until(seconds)
    Timeout.timeout(seconds) { sleep 0.05 until yield }
  end

# rwm in a session of its own, with no controlling terminal, as in CI: it
# gives tasks and children process groups of their own only then, so these
# specs check the same thing whether or not they run from a terminal.
def without_terminal(*command)
  [RbConfig.ruby, "-e", "Process.setsid; exec(*ARGV)", *command]
end

  def alive?(pid)
    Process.kill(0, pid)
    true
  rescue Errno::ESRCH
    false
  end

  describe "output" do
    it "prints each line while the task is still running" do
      Dir.mktmpdir do |dir|
        create_fixture_workspace(dir, packages: { auth: { type: :lib } })
        workspace = Rwm::Workspace.find(dir)
        graph = Rwm::DependencyGraph.build(workspace)
        go = File.join(dir, "go")
        task = "puts 'first'; $stdout.flush; sleep 0.05 until File.exist?(#{go.inspect}); puts 'second'"
        runner = Rwm::TaskRunner.new(graph, packages: workspace.packages)

        output = StringIO.new
        $stdout = output
        thread = Thread.new { runner.run_command { |_pkg| ["ruby", "-e", task] } }
        begin
          wait_until(20) { output.string.include?("[auth] first") }
          expect(output.string).not_to include("second")
        ensure
          File.write(go, "")
          thread.join
          $stdout = STDOUT
        end

        expect(output.string).to include("[auth] first\n[auth] second\n")
        expect(runner.results.first.output).to include("[auth] second")
      end
    end
  end

  describe "when output cannot be written (a closed terminal, a closed pipe)" do
    def workspace_for_closed_output(dir, billing_fails: false)
      rakefile = %(task(:ping) { 3.times { |i| puts "line \#{i}" }; File.write("ran", "") }\n)
      failing = %(task(:ping) { File.write("ran", ""); abort "billing broke" }\n)
      create_fixture_workspace(dir, packages: {
                                 auth: { type: :lib, rakefile_content: rakefile },
                                 billing: { type: :lib, rakefile_content: billing_fails ? failing : rakefile }
                               })
    end

    # Runs rwm with stdout on a pipe. rwm's stdout on a pipe is buffered unless
    # rwm says otherwise, so a write error can surface later, in the flush
    # Process.spawn does before it forks. The reader goes away once it has seen
    # `until_seen` (as head would), or at once when that is nil. Returns the
    # exit code and what went to stderr.
    def run_with_closing_stdout(dir, until_seen:)
      reader, writer = IO.pipe
      writer.sync = false
      head = Thread.new do
        seen = +""
        seen << reader.readpartial(4096) until until_seen.nil? || seen.include?(until_seen)
      rescue EOFError
        nil
      ensure
        reader.close
      end
      head.join if until_seen.nil?

      err = StringIO.new
      $stdout = writer
      $stderr = err
      code = begin
        Dir.chdir(dir) { Rwm::CLI.run(%w[run ping --no-cache --concurrency 1]) }
      ensure
        $stdout = STDOUT
        $stderr = STDERR
        head.join(5)
        begin
          writer.close
        rescue SystemCallError
          nil
        end
      end
      [code, err.string]
    end

    def expect_both_ran(dir)
      %w[auth billing].each do |name|
        expect(File).to exist(File.join(dir, "libs", name, "ran")), "#{name} did not run"
      end
    end

    it "finishes the run quietly with the tasks' exit code when its output closes partway through" do
      Dir.mktmpdir do |dir|
        workspace_for_closed_output(dir)

        code, err = run_with_closing_stdout(dir, until_seen: "Running `rake ping`")

        expect_both_ran(dir)
        expect(code).to eq(0), err
        expect(err).to be_empty
      end
    end

    it "runs every task when its output is closed before it starts (rwm run ... | true)" do
      Dir.mktmpdir do |dir|
        workspace_for_closed_output(dir)

        code, err = run_with_closing_stdout(dir, until_seen: nil)

        expect_both_ran(dir)
        expect(code).to eq(0), err
      end
    end

    it "still exits 1 for a failed task when its output is closed" do
      Dir.mktmpdir do |dir|
        workspace_for_closed_output(dir, billing_fails: true)

        code, err = run_with_closing_stdout(dir, until_seen: "Running `rake ping`")

        expect_both_ran(dir)
        expect(code).to eq(1), err
        expect(err).to include("billing")
      end
    end
  end

  describe "when writing a task's output fails" do
    it "keeps draining the task, so a task writing more than a pipe holds still finishes" do
      Dir.mktmpdir do |dir|
        create_fixture_workspace(dir, packages: { auth: { type: :lib } })
        workspace = Rwm::Workspace.find(dir)
        graph = Rwm::DependencyGraph.build(workspace)
        runner = Rwm::TaskRunner.new(graph, packages: workspace.packages)
        closed = Object.new
        def closed.print(*) = raise(IOError, "closed stream")
        def closed.write(*) = raise(IOError, "closed stream")
        def closed.flush = nil

        $stdout = closed
        begin
          Timeout.timeout(30) do
            runner.run_command { |_pkg| ["ruby", "-e", "5000.times { puts 'x' * 100 }"] }
          end
        ensure
          $stdout = STDOUT
        end

        expect(runner.results.first.status).to eq(:passed), runner.results.first.output[0, 300]
        expect(runner.results.first.output.lines.size).to eq(5000)
      end
    end
  end

  # Outside a task run (#62): here rwm's task probe loads a Rakefile that
  # hangs while loading, in a child of its own.
  describe "when rwm is signalled outside a task run" do
    def hanging_probe_workspace(dir)
      rakefile = %(File.write(File.join(__dir__, "probe.pid"), Process.pid.to_s)\nsleep 30\ntask(:ping) { }\n)
      create_fixture_workspace(dir, packages: { auth: { type: :lib, rakefile_content: rakefile } })
      File.join(dir, "libs", "auth", "probe.pid")
    end

    it "exits 130 without a backtrace when signalled twice" do
      Dir.mktmpdir do |dir|
        rakefile = %(File.write(File.join(__dir__, "probe.pid"), Process.pid.to_s)\nsleep 30\ntask(:ping) { }\n)
        create_fixture_workspace(dir, packages: { auth: { type: :lib, rakefile_content: rakefile } })
        pid_file = File.join(dir, "libs", "auth", "probe.pid")
        log = File.join(dir, "rwm.log")
        rwm_pid = Bundler.with_unbundled_env do
          Process.spawn(*without_terminal(RbConfig.ruby, "-I", BinHelper::LIB, BinHelper::BIN, "ping", "--no-cache"),
                        chdir: dir, out: log, err: log)
        end
        probe_pid = nil
        begin
          wait_until(30) { File.exist?(pid_file) && !File.read(pid_file).empty? }
          probe_pid = File.read(pid_file).to_i

          Process.kill("TERM", rwm_pid)
          sleep 0.5
          Process.kill("TERM", rwm_pid)
          status = Timeout.timeout(15) { Process.wait2(rwm_pid).last }

          expect(status.exitstatus).to eq(130), "#{status.inspect}\n#{File.read(log)}"
          expect(File.read(log)).not_to include("Interrupt (Interrupt)")
          wait_until(5) { !alive?(probe_pid) }
        ensure
          [rwm_pid, probe_pid].compact.each { |pid| Process.kill("KILL", pid) if alive?(pid) }
        end
      end
    end

    %w[TERM HUP INT].each do |signal|
      it "exits 130 on SIG#{signal} and leaves no probe running" do
        Dir.mktmpdir do |dir|
          pid_file = hanging_probe_workspace(dir)
          log = File.join(dir, "rwm.log")
          rwm_pid = Bundler.with_unbundled_env do
            Process.spawn(*without_terminal(RbConfig.ruby, "-I", BinHelper::LIB, BinHelper::BIN, "ping", "--no-cache"),
                          chdir: dir, out: log, err: log)
          end
          probe_pid = nil
          begin
            wait_until(30) { File.exist?(pid_file) && !File.read(pid_file).empty? }
            probe_pid = File.read(pid_file).to_i

            Process.kill(signal, rwm_pid)
            status = Timeout.timeout(10) { Process.wait2(rwm_pid).last }

            expect(status.exitstatus).to eq(130), "#{status.inspect}\n#{File.read(log)}"
            wait_until(5) { !alive?(probe_pid) }
          ensure
            [rwm_pid, probe_pid].compact.each { |pid| Process.kill("KILL", pid) if alive?(pid) }
          end
        end
      end
    end
  end

  # A process outside the terminal's foreground group is stopped when it reads
  # the terminal, so with a terminal tasks stay in rwm's group and can prompt;
  # without one (CI) each leads its own group, so stopping it stops what it
  # started (#63).
  describe "the task's process group" do
    def task_groups(terminal:)
      allow(Rwm::Subprocess).to receive(:terminal?).and_return(terminal)
      Dir.mktmpdir do |dir|
        create_fixture_workspace(dir, packages: { auth: { type: :lib } })
        workspace = Rwm::Workspace.find(dir)
        runner = Rwm::TaskRunner.new(Rwm::DependencyGraph.build(workspace), packages: workspace.packages, buffered: true)
        $stdout = StringIO.new
        begin
          runner.run_command { |_pkg| ["ruby", "-e", "print Process.pid, ' ', Process.getpgrp"] }
        ensure
          $stdout = STDOUT
        end
        runner.results.first.output.delete_prefix("[auth] ").split.map(&:to_i)
      end
    end

    it "keeps tasks in rwm's group when rwm has a terminal, so they can prompt on it" do
      _, pgrp = task_groups(terminal: true)

      expect(pgrp).to eq(Process.getpgrp)
    end

    it "gives each task a group of its own when rwm has no terminal" do
      pid, pgrp = task_groups(terminal: false)

      expect(pgrp).to eq(pid)
    end
  end

  describe "process tracking" do
    it "keeps a finished task's pid reserved while something it started still holds its output" do
      Dir.mktmpdir do |dir|
        create_fixture_workspace(dir, packages: { auth: { type: :lib } })
        workspace = Rwm::Workspace.find(dir)
        graph = Rwm::DependencyGraph.build(workspace)
        release = File.join(dir, "release")
        task = "fork { Process.setsid; sleep 0.05 until File.exist?(#{release.inspect}) }; puts 'leader done'; $stdout.flush"
        runner = Rwm::TaskRunner.new(graph, packages: workspace.packages)

        output = StringIO.new
        $stdout = output
        thread = Thread.new { runner.run_command { |_pkg| ["ruby", "-e", task] } }
        begin
          wait_until(20) { output.string.include?("leader done") }
          leader = runner.instance_variable_get(:@children)["auth"]
          wait_until(5) { `ps -o stat= -p #{leader}`.strip.start_with?("Z") }
        ensure
          File.write(release, "")
          thread.join
          $stdout = STDOUT
        end

        expect(runner.instance_variable_get(:@children)).to be_empty
      end
    end
  end

  describe "when rwm alone is signalled (CI cancellation, a timeout wrapper)" do
    # The task spawns a long-running child and records its pid, so the spec can
    # check that nothing outlives rwm. The command is an argv array: a string
    # with quotes would run through /bin/sh, and the pid would be the shell's.
    def workspace_with_child(dir, child_command, own_output: false, child_writes_pid: false)
      spawn_options = own_output ? ", out: File::NULL, err: File::NULL" : ""
      record_pid = child_writes_pid ? "" : %(File.write("child.pid", pid.to_s)\n)
      rakefile = <<~RUBY
        task :ping do
          pid = spawn(*#{child_command.inspect}#{spawn_options})
          #{record_pid}Process.wait(pid)
        end
      RUBY
      create_fixture_workspace(dir, packages: { auth: { type: :lib, rakefile_content: rakefile } })
      File.join(dir, "libs", "auth", "child.pid")
    end

    def start_rwm(dir, ignoring: nil)
      log = File.join(dir, "rwm.log")
      command = [RbConfig.ruby, "-I", BinHelper::LIB, BinHelper::BIN, "ping", "--no-cache"]
      # exec keeps an ignored disposition, the way nohup hands it to rwm.
      command = [RbConfig.ruby, "-e", "trap(#{ignoring.inspect}, 'IGNORE'); exec(*ARGV)", *command] if ignoring
      pid = Bundler.with_unbundled_env { Process.spawn(*without_terminal(*command), chdir: dir, out: log, err: log) }
      [pid, log]
    end

    def interrupt_and_check(signal, child_command, within:, own_output: false, child_writes_pid: false)
      Dir.mktmpdir do |dir|
        pid_file = workspace_with_child(dir, child_command, own_output: own_output, child_writes_pid: child_writes_pid)
        rwm_pid, log = start_rwm(dir)
        child_pid = nil
        begin
          wait_until(30) { File.exist?(pid_file) && !File.read(pid_file).empty? }
          child_pid = File.read(pid_file).to_i

          Process.kill(signal, rwm_pid)
          status = Timeout.timeout(within) { Process.wait2(rwm_pid).last }

          expect(status.exitstatus).to eq(130), File.read(log)
          wait_until(5) { !alive?(child_pid) }
        ensure
          Process.kill("KILL", child_pid) if child_pid && alive?(child_pid)
          if alive?(rwm_pid)
            Process.kill("KILL", rwm_pid)
            Process.wait(rwm_pid)
          end
        end
      end
    end

    it "stops the task's processes on SIGINT and exits 130" do
      interrupt_and_check("INT", %w[sleep 30], within: 10)
    end

    it "stops the task's processes on SIGTERM and exits 130" do
      interrupt_and_check("TERM", %w[sleep 30], within: 10)
    end

    it "stops the task's processes on SIGHUP (terminal closed, SSH dropped)" do
      interrupt_and_check("HUP", %w[sleep 30], within: 10)
    end

    it "stops the task's processes on SIGQUIT" do
      interrupt_and_check("QUIT", %w[sleep 30], within: 10)
    end

    it "kills a process that ignores SIGTERM and does not hold the task's output" do
      interrupt_and_check("INT", ["ruby", "-e", 'trap("TERM") {}; File.write("child.pid", Process.pid.to_s); sleep 30'], within: 15, own_output: true, child_writes_pid: true)
    end

    it "suspends the task's processes on SIGTSTP and resumes them on SIGCONT" do
      Dir.mktmpdir do |dir|
        pid_file = workspace_with_child(dir, %w[sleep 30])
        rwm_pid, = start_rwm(dir)
        child_pid = nil
        state = ->(pid) { `ps -o stat= -p #{pid}`.strip }
        begin
          wait_until(30) { File.exist?(pid_file) && !File.read(pid_file).empty? }
          child_pid = File.read(pid_file).to_i

          Process.kill("TSTP", rwm_pid)
          wait_until(5) { state.call(child_pid).start_with?("T") && state.call(rwm_pid).start_with?("T") }

          Process.kill("CONT", rwm_pid)
          wait_until(5) { !state.call(child_pid).start_with?("T") && !state.call(rwm_pid).start_with?("T") }
        ensure
          Process.kill("INT", rwm_pid) if alive?(rwm_pid)
          Timeout.timeout(10) { Process.wait(rwm_pid) } if alive?(rwm_pid)
          Process.kill("KILL", child_pid) if child_pid && alive?(child_pid)
        end
      end
    end

    it "keeps running through SIGHUP when it was started with SIGHUP ignored (nohup)" do
      Dir.mktmpdir do |dir|
        pid_file = workspace_with_child(dir, %w[sleep 30])
        rwm_pid, log = start_rwm(dir, ignoring: "HUP")
        child_pid = nil
        begin
          wait_until(30) { File.exist?(pid_file) && !File.read(pid_file).empty? }
          child_pid = File.read(pid_file).to_i

          Process.kill("HUP", rwm_pid)
          sleep 1

          expect(alive?(rwm_pid)).to be(true), File.read(log)
          expect(alive?(child_pid)).to be true
        ensure
          Process.kill("INT", rwm_pid) if alive?(rwm_pid)
          Timeout.timeout(10) { Process.wait(rwm_pid) }
          Process.kill("KILL", child_pid) if child_pid && alive?(child_pid)
        end
      end
    end

    it "returns well before the grace period when every task exits on SIGTERM" do
      Dir.mktmpdir do |dir|
        pid_file = workspace_with_child(dir, %w[sleep 30])
        rwm_pid, log = start_rwm(dir)
        begin
          wait_until(30) { File.exist?(pid_file) && !File.read(pid_file).empty? }

          started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
          Process.kill("INT", rwm_pid)
          Timeout.timeout(10) { Process.wait(rwm_pid) }
          elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started

          expect(elapsed).to be < Rwm::TaskRunner::KILL_AFTER - 0.5, "took #{elapsed.round(2)}s\n#{File.read(log)}"
        ensure
          if alive?(rwm_pid)
            Process.kill("KILL", rwm_pid)
            Process.wait(rwm_pid)
          end
        end
      end
    end

    it "kills a process that ignores SIGTERM" do
      interrupt_and_check("INT", ["ruby", "-e", 'trap("TERM") {}; File.write("child.pid", Process.pid.to_s); sleep 30'], within: 15, child_writes_pid: true)
    end
  end
end
