# frozen_string_literal: true

require "spec_helper"
require "timeout"

RSpec.describe "Running task processes" do
  def wait_until(seconds)
    Timeout.timeout(seconds) { sleep 0.05 until yield }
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

    def start_rwm(dir)
      log = File.join(dir, "rwm.log")
      pid = Bundler.with_unbundled_env do
        Process.spawn(RbConfig.ruby, "-I", BinHelper::LIB, BinHelper::BIN, "ping", "--no-cache",
                      chdir: dir, out: log, err: log)
      end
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

    it "kills a process that ignores SIGTERM" do
      interrupt_and_check("INT", ["ruby", "-e", 'trap("TERM") {}; File.write("child.pid", Process.pid.to_s); sleep 30'], within: 15, child_writes_pid: true)
    end
  end
end
