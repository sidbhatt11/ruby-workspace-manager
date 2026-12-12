# frozen_string_literal: true

require "spec_helper"
require "timeout"

RSpec.describe Rwm::TaskProbe do
  def package_with_rakefile(dir, rakefile)
    create_fixture_workspace(dir, packages: { auth: { type: :lib, rakefile_content: rakefile } })
    Rwm::Workspace.find(dir).find_package("auth")
  end

  describe ".task_defined?" do
    it "finds a task that has no description" do
      Dir.mktmpdir do |dir|
        pkg = package_with_rakefile(dir, "task :spec do; end\n")
        expect(described_class.task_defined?(pkg.path, "spec")).to be true
      end
    end

    it "finds a namespaced task" do
      Dir.mktmpdir do |dir|
        pkg = package_with_rakefile(dir, "namespace(:db) { task :migrate do; end }\n")
        expect(described_class.task_defined?(pkg.path, "db:migrate")).to be true
      end
    end

    it "does not count a task whose name only starts with the one asked for" do
      Dir.mktmpdir do |dir|
        pkg = package_with_rakefile(dir, "task \"spec:models\" do; end\n")
        expect(described_class.task_defined?(pkg.path, "spec")).to be false
      end
    end

    it "reports a task that is not defined" do
      Dir.mktmpdir do |dir|
        pkg = package_with_rakefile(dir, "task :spec do; end\n")
        expect(described_class.task_defined?(pkg.path, "specc")).to be false
      end
    end

    it "ignores task arguments when probing" do
      Dir.mktmpdir do |dir|
        pkg = package_with_rakefile(dir, "task :seed, [:count] do; end\n")
        expect(described_class.task_defined?(pkg.path, "seed[10]")).to be true
      end
    end

    it "finds a task that a rule would create" do
      Dir.mktmpdir do |dir|
        pkg = package_with_rakefile(dir, "rule \".o\" => \".c\" do |t|; end\n")
        File.write(File.join(pkg.path, "foo.c"), "")

        expect(described_class.task_defined?(pkg.path, "foo.o")).to be true
        expect(described_class.task_defined?(pkg.path, "bar.o")).to be false
      end
    end

    it "does not count a path that merely exists as a task" do
      Dir.mktmpdir do |dir|
        pkg = package_with_rakefile(dir, "task :lint do; end\n")
        FileUtils.mkdir_p(File.join(pkg.path, "spec"))

        expect(described_class.task_defined?(pkg.path, "spec")).to be false
      end
    end

    it "answers despite output from the Rakefile that is not valid UTF-8" do
      Dir.mktmpdir do |dir|
        rakefile = "# encoding: iso-8859-1\nputs \"caf\\xE9\"\ndesc \"caf\\xE9\"\ntask :spec do; end\n".b
        pkg = package_with_rakefile(dir, rakefile)

        expect(described_class.task_defined?(pkg.path, "spec")).to be true
      end
    end

    it "returns nil instead of raising when bundle cannot be started" do
      Dir.mktmpdir do |dir|
        pkg = package_with_rakefile(dir, "task :spec do; end\n")
        allow(Rwm::Subprocess).to receive(:capture3).and_raise(Errno::ENOENT, "bundle")

        expect(described_class.task_defined?(pkg.path, "spec")).to be_nil
      end
    end

    it "returns nil when the Rakefile cannot be loaded" do
      Dir.mktmpdir do |dir|
        pkg = package_with_rakefile(dir, "raise 'broken Rakefile'\n")
        expect(described_class.task_defined?(pkg.path, "spec")).to be_nil
      end
    end
  end

  describe ".without_args" do
    it "drops a trailing argument list" do
      expect(described_class.without_args("seed[10,fast]")).to eq("seed")
      expect(described_class.without_args("db:seed")).to eq("db:seed")
      expect(described_class.without_args("a[b]c")).to eq("a[b]c")
    end

    it "handles a long run of brackets in linear time (CodeQL rb/polynomial-redos)" do
      brackets = "[" * 200_000
      result = Timeout.timeout(1) { described_class.without_args(brackets) }
      expect(result).to eq(brackets)
    end
  end

  describe ".task_defined_in" do
    it "probes each package and returns the answers by name" do
      Dir.mktmpdir do |dir|
        create_fixture_workspace(dir, packages: {
          auth: { type: :lib, rakefile_content: "task :lint do; end\n" },
          billing: { type: :lib, rakefile_content: "task :spec do; end\n" }
        })
        workspace = Rwm::Workspace.find(dir)

        expect(described_class.task_defined_in(workspace.packages, "lint")).to eq("auth" => true, "billing" => false)
      end
    end
  end
end
