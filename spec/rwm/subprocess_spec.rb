# frozen_string_literal: true

require "spec_helper"
require "timeout"

RSpec.describe Rwm::Subprocess do
  def alive?(pid)
    Process.kill(0, pid)
    true
  rescue Errno::ESRCH
    false
  end

  it "returns output and status the way Open3.capture3 does" do
    out, err, status = described_class.capture3("ruby", "-e", "puts :out; warn :err; exit 3")

    expect([out, err, status.exitstatus]).to eq(["out\n", "err\n", 3])
  end

  before { described_class.reset }
  after { described_class.reset }

  # A child outside the terminal's foreground group is stopped when it reads
  # the terminal (an ssh passphrase prompt during bundle install).
  it "keeps the child in rwm's process group when rwm has a terminal" do
    allow(described_class).to receive(:controlling_terminal?).and_return(true)
    described_class.reset

    out, = described_class.capture3("ruby", "-e", "print Process.getpgrp")

    expect(out.to_i).to eq(Process.getpgrp)
  end

  # Without one (CI), signalling the group stops whatever the child started.
  it "gives the child a process group of its own when rwm has no terminal" do
    allow(described_class).to receive(:controlling_terminal?).and_return(false)
    described_class.reset

    out, = described_class.capture3("ruby", "-e", "print [Process.pid, Process.getpgrp].join(' ')")

    pid, pgrp = out.split.map(&:to_i)
    expect(pgrp).to eq(pid)
  end

  it "starts nothing once rwm is stopping" do
    described_class.stop

    out, err, status = described_class.capture3("ruby", "-e", "exit 0")

    expect([out, err, status.success?]).to eq(["", "", false])
  end

  # The child exits on SIGTERM and is reaped by whoever waits on it next.
  def gone?(pid)
    Process.waitpid(pid, Process::WNOHANG) ? true : !alive?(pid)
  rescue Errno::ECHILD
    !alive?(pid)
  end

  it "sends SIGTERM to the child of a capture interrupted while it waits" do
    Dir.mktmpdir do |dir|
      pid_file = File.join(dir, "child.pid")
      worker = Thread.new do
        described_class.capture3("ruby", "-e", %(File.write(#{pid_file.inspect}, Process.pid.to_s); sleep 30))
      rescue Interrupt
        nil
      end
      Timeout.timeout(20) { sleep 0.05 until File.exist?(pid_file) && !File.read(pid_file).empty? }
      child = File.read(pid_file).to_i

      worker.raise(Interrupt)
      worker.join

      Timeout.timeout(5) { sleep 0.05 until gone?(child) }
    end
  end

  it "stops the children of a worker pool before an interrupt leaves join_workers" do
    Dir.mktmpdir do |dir|
      pid_file = File.join(dir, "child.pid")
      workers = [Thread.new { described_class.capture3("ruby", "-e", %(File.write(#{pid_file.inspect}, Process.pid.to_s); sleep 30)) }]
      Timeout.timeout(20) { sleep 0.05 until File.exist?(pid_file) && !File.read(pid_file).empty? }
      child = File.read(pid_file).to_i
      joiner = Thread.new do
        described_class.join_workers(workers)
      rescue Interrupt
        :interrupted
      end
      sleep 0.2

      joiner.raise(Interrupt)

      expect(joiner.value).to eq(:interrupted)
      expect(workers).to all(satisfy { |worker| !worker.alive? })
      Timeout.timeout(5) { sleep 0.05 until gone?(child) }
    end
  end

  it "lets the interrupt through join_workers, joining every worker, when one already failed" do
    failed = Thread.new { raise "boom" }
    failed.report_on_exception = false
    sleeper = Thread.new { sleep 30 }
    joiner = Thread.new do
      described_class.join_workers([sleeper, failed])
    rescue Interrupt
      :interrupted
    rescue StandardError => e
      e.message
    end
    sleep 0.2

    joiner.raise(Interrupt)

    expect(joiner.value).to eq(:interrupted)
    expect(sleeper.alive?).to be false
  end

  # The CLI trap runs on the main thread, and Thread.handle_interrupt does not
  # hold back trap code: an Interrupt raised while Process.spawn has created
  # the child but not returned its pid would leave the child unknown.
  it "stops a child created on the main thread just as an interrupt arrives" do
    Dir.mktmpdir do |dir|
      pid_file = File.join(dir, "child.pid")
      previous = Signal.trap("INT") { raise Interrupt if described_class.stop && described_class.interrupt_now? }
      allow(Process).to receive(:spawn).and_wrap_original do |spawn, *args, **opts|
        pid = spawn.call(*args, **opts)
        Process.kill("INT", Process.pid) # the child exists; its pid is not returned yet
        sleep 0.5
        pid
      end
      begin
        expect { described_class.capture3("ruby", "-e", %(File.write(#{pid_file.inspect}, Process.pid.to_s); sleep 30)) }
          .to raise_error(Interrupt)
      ensure
        Signal.trap("INT", previous)
      end

      Timeout.timeout(20) { sleep 0.05 until File.exist?(pid_file) && !File.read(pid_file).empty? }
      child = File.read(pid_file).to_i
      Timeout.timeout(5) { sleep 0.05 until gone?(child) }
    end
  end

  it "marks rwm as stopping, reporting the first time only" do
    expect([described_class.stop, described_class.stop]).to eq([true, false])
    expect(described_class.stopping?).to be true
  end

  # As happens to a probe worker when rwm exits after an interrupt.
  it "sends SIGTERM to a worker thread's child when the thread is killed" do
    Dir.mktmpdir do |dir|
      pid_file = File.join(dir, "child.pid")
      worker = Thread.new { described_class.capture3("ruby", "-e", %(File.write(#{pid_file.inspect}, Process.pid.to_s); sleep 30)) }
      Timeout.timeout(20) { sleep 0.05 until File.exist?(pid_file) && !File.read(pid_file).empty? }
      child = File.read(pid_file).to_i

      worker.kill
      worker.join

      Timeout.timeout(5) { sleep 0.05 until gone?(child) }
    end
  end
end
