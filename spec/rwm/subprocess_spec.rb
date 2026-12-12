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
    described_class.terminate_all

    out, err, status = described_class.capture3("ruby", "-e", "exit 0")

    expect([out, err, status.success?]).to eq(["", "", false])
  end

  it "stops the child of a capture interrupted while it waits" do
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
      described_class.finish_stopping

      expect(alive?(child)).to be false
    end
  end

  it "stops a running child after an interrupt, killing it when it ignores SIGTERM" do
    Dir.mktmpdir do |dir|
      pid_file = File.join(dir, "child.pid")
      script = %(trap("TERM") {}; File.write(#{pid_file.inspect}, Process.pid.to_s); sleep 30)
      worker = Thread.new { described_class.capture3("ruby", "-e", script) }
      Timeout.timeout(20) { sleep 0.05 until File.exist?(pid_file) && !File.read(pid_file).empty? }
      child = File.read(pid_file).to_i

      described_class.terminate_all
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      described_class.finish_stopping
      elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started

      Timeout.timeout(5) { worker.join }
      expect(alive?(child)).to be false
      expect(elapsed).to be >= described_class::KILL_AFTER - 0.5
    end
  end
end
