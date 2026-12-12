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
