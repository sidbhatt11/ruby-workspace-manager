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

  describe "when rwm alone is signalled (CI cancellation, a timeout wrapper)" do
    # The task spawns a long-running child and records its pid, so the spec can
    # check that nothing outlives rwm.
    def workspace_with_child(dir, child_command)
      rakefile = <<~RUBY
        task :ping do
          pid = spawn(#{child_command.inspect})
          File.write("child.pid", pid.to_s)
          Process.wait(pid)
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

    def interrupt_and_check(signal, child_command, within:)
      Dir.mktmpdir do |dir|
        pid_file = workspace_with_child(dir, child_command)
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
      interrupt_and_check("INT", "sleep 30", within: 10)
    end

    it "stops the task's processes on SIGTERM and exits 130" do
      interrupt_and_check("TERM", "sleep 30", within: 10)
    end

    it "kills a process that ignores SIGTERM" do
      interrupt_and_check("INT", %(ruby -e 'trap("TERM") {}; sleep 30'), within: 15)
    end
  end
end
