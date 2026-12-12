# frozen_string_literal: true

require "spec_helper"
require "yaml"

RSpec.describe Rwm::Overcommit do
  describe "#setup" do
    it "creates .overcommit.yml with rwm hooks" do
      Dir.mktmpdir do |dir|
        overcommit = described_class.new(dir)
        allow(overcommit).to receive(:system).and_return(true)

        overcommit.setup

        config = YAML.safe_load(File.read(File.join(dir, ".overcommit.yml")))
        expect(config["PrePush"]["RwmCheck"]).to eq("enabled" => true, "command" => %w[bundle exec rwm check])
        expect(config["PostCommit"]["RwmGraph"]["command"]).to start_with("sh", "-c")
        expect(config["PostCommit"]["RwmGraph"]["command"].last).to include("git diff-tree", "bundle exec rwm graph")
      end
    end

    it "merges into existing .overcommit.yml without clobbering" do
      Dir.mktmpdir do |dir|
        existing = {
          "PreCommit" => { "RuboCop" => { "enabled" => true } },
          "PostCommit" => { "BundleAudit" => { "enabled" => true } }
        }
        File.write(File.join(dir, ".overcommit.yml"), YAML.dump(existing))

        overcommit = described_class.new(dir)
        allow(overcommit).to receive(:system).and_return(true)

        overcommit.setup

        config = YAML.safe_load(File.read(File.join(dir, ".overcommit.yml")))
        # Existing hooks preserved
        expect(config["PreCommit"]["RuboCop"]["enabled"]).to be true
        expect(config["PostCommit"]["BundleAudit"]["enabled"]).to be true
        # RWM hooks added
        expect(config["PrePush"]["RwmCheck"]).to eq("enabled" => true, "command" => %w[bundle exec rwm check])
        expect(config["PostCommit"]["RwmGraph"]["command"]).to start_with("sh", "-c")
        expect(config["PostCommit"]["RwmGraph"]["command"].last).to include("git diff-tree", "bundle exec rwm graph")
      end
    end

    def setup_with(dir, content)
      path = File.join(dir, ".overcommit.yml")
      File.write(path, content)
      overcommit = described_class.new(dir)
      allow(overcommit).to receive(:system).and_return(true)
      overcommit.setup
      File.read(path)
    end

    def rwm_hooks_enabled?(yaml)
      config = YAML.safe_load(yaml)
      config.dig("PrePush", "RwmCheck", "enabled") == true && config.dig("PostCommit", "RwmGraph", "enabled") == true
    end

    it "keeps the user's comments and layout when adding its hooks" do
      Dir.mktmpdir do |dir|
        original = <<~YAML
          # Team overcommit settings. Do not reorder.
          PreCommit:
            RuboCop:
              enabled: true   # style gate

          PostCommit:
            # audit after every commit
            BundleAudit:
              enabled: true
        YAML

        result = setup_with(dir, original)

        original.each_line { |line| expect(result).to include(line) }
        expect(rwm_hooks_enabled?(result)).to be true
      end
    end

    it "leaves a file that already enables its hooks byte for byte" do
      Dir.mktmpdir do |dir|
        original = "# keep\nPrePush:\n  RwmCheck:\n    enabled: true\nPostCommit:\n  RwmGraph:\n    enabled: true\n"

        expect(setup_with(dir, original)).to eq(original)
      end
    end

    # Before #58, rwm wrote CustomScript entries with no command, which
    # Overcommit never ran.
    it "adds working hooks next to the CustomScript entries an older rwm wrote" do
      Dir.mktmpdir do |dir|
        original = "# Added by rwm: runs rwm's PrePush hook script.\nPrePush:\n  CustomScript:\n    enabled: true\n"

        result = setup_with(dir, original)

        expect(rwm_hooks_enabled?(result)).to be true
        expect(YAML.safe_load(result).dig("PrePush", "CustomScript")).to eq("enabled" => true)
      end
    end

    it "leaves a hook the user turned off alone and says what to add" do
      Dir.mktmpdir do |dir|
        original = "PrePush:\n  RwmCheck:\n    enabled: false\n"

        result = nil
        expect { result = setup_with(dir, original) }.to output(/PrePush.*RwmCheck.*enabled: true/m).to_stderr

        expect(result).to start_with(original)
        expect(YAML.safe_load(result).dig("PrePush", "RwmCheck", "enabled")).to be false
      end
    end

    it "leaves a section whose values are not mappings alone instead of crashing" do
      ["PrePush:\n  RwmCheck: true\n", "PrePush: true\n"].each do |original|
        Dir.mktmpdir do |dir|
          result = nil
          expect { result = setup_with(dir, original) }.to output(/PrePush/).to_stderr

          expect(result).to start_with(original)
        end
      end
    end

    it "leaves a section written in flow style alone and says what to add" do
      Dir.mktmpdir do |dir|
        original = "PostCommit: { BundleAudit: { enabled: true } }\n"

        result = nil
        expect { result = setup_with(dir, original) }.to output(/PostCommit/).to_stderr

        expect(result).to start_with(original)
        expect(YAML.safe_load(result)["PostCommit"]).to eq("BundleAudit" => { "enabled" => true })
      end
    end

    it "is idempotent — running twice produces the same result" do
      Dir.mktmpdir do |dir|
        overcommit = described_class.new(dir)
        allow(overcommit).to receive(:system).and_return(true)

        overcommit.setup
        first_config = File.read(File.join(dir, ".overcommit.yml"))

        overcommit.setup
        second_config = File.read(File.join(dir, ".overcommit.yml"))

        expect(first_config).to eq(second_config)
      end
    end

    it "writes the config even when overcommit install fails" do
      Dir.mktmpdir do |dir|
        overcommit = described_class.new(dir)
        allow(overcommit).to receive(:system).and_return(false)

        result = overcommit.setup

        expect(result).to be false
        expect(File.exist?(File.join(dir, ".overcommit.yml"))).to be true
      end
    end

    it "does not call sign when install fails" do
      Dir.mktmpdir do |dir|
        overcommit = described_class.new(dir)
        allow(overcommit).to receive(:system).and_return(false)

        overcommit.setup

        # install is called once, sign is NOT called
        expect(overcommit).to have_received(:system).with(
          "bundle", "exec", "overcommit", "--install",
          hash_including(chdir: dir)
        ).once
        expect(overcommit).not_to have_received(:system).with(
          "bundle", "exec", "overcommit", "--sign",
          hash_including(chdir: dir)
        )
      end
    end

    # Signing approves every unsigned change of that kind, a teammate's too,
    # so it is left to the user.
    it "never signs anything, and reports when it changed the config" do
      Dir.mktmpdir do |dir|
        overcommit = described_class.new(dir)
        allow(overcommit).to receive(:system).and_return(true)

        overcommit.setup
        expect(overcommit.changed_config).to be true
        overcommit.setup
        expect(overcommit.changed_config).to be false

        expect(overcommit).not_to have_received(:system).with("bundle", "exec", "overcommit", "--sign", any_args)
      end
    end

    # overcommit --install approves the configuration as it stands.
    it "installs Overcommit before adding its hooks, so the install approves only the user's config" do
      Dir.mktmpdir do |dir|
        config = File.join(dir, ".overcommit.yml")
        File.write(config, "# mine\n")
        at_install = nil
        overcommit = described_class.new(dir)
        allow(overcommit).to receive(:system) { at_install = File.read(config) }

        overcommit.setup

        expect(at_install).to eq("# mine\n")
        expect(File.read(config)).to include("RwmCheck:")
      end
    end

    # What overcommit --install leaves: its hook script, and the hooks git runs
    # pointing at it.
    def fake_overcommit_install(dir)
      system("git", "init", "--quiet", dir)
      hooks = File.join(dir, ".git", "hooks")
      File.write(File.join(hooks, "overcommit-hook"), "#!/usr/bin/env ruby\n# overcommit\n")
      %w[pre-push post-commit].each { |hook| File.symlink("overcommit-hook", File.join(hooks, hook)) }
      hooks
    end

    it "does not install again once Overcommit's hooks are installed" do
      Dir.mktmpdir do |dir|
        fake_overcommit_install(dir)
        overcommit = described_class.new(dir)
        allow(overcommit).to receive(:system).and_return(true)

        expect(overcommit.setup).to be true
        expect(overcommit).not_to have_received(:system)
      end
    end

    # Reinstalling would approve .overcommit.yml as it stands, so it is left to
    # the user.
    it "reports a hook another tool replaced instead of reinstalling" do
      Dir.mktmpdir do |dir|
        hooks = fake_overcommit_install(dir)
        File.delete(File.join(hooks, "pre-push"))
        File.write(File.join(hooks, "pre-push"), "#!/bin/sh\nnpx husky\n")
        overcommit = described_class.new(dir)
        allow(overcommit).to receive(:system).and_return(true)

        expect(overcommit.setup).to be false
        expect(overcommit.replaced_hooks).to eq(["pre-push"])
        expect(overcommit).not_to have_received(:system)
      end
    end

    it "returns true when overcommit installs successfully" do
      Dir.mktmpdir do |dir|
        overcommit = described_class.new(dir)
        allow(overcommit).to receive(:system).and_return(true)

        expect(overcommit.setup).to be true
      end
    end
  end
end
