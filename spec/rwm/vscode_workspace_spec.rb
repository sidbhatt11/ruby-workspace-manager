# frozen_string_literal: true

require "spec_helper"
require "json"

RSpec.describe Rwm::VscodeWorkspace do
  describe "#file_path" do
    it "uses the directory basename for the filename" do
      ws = described_class.new("/home/user/my-project")
      expect(ws.file_path).to eq("/home/user/my-project/my-project.code-workspace")
    end
  end

  describe "#generate" do
    it "creates file with only root folder when packages is empty" do
      Dir.mktmpdir("test-workspace") do |dir|
        ws = described_class.new(dir)
        ws.generate([])

        data = JSON.parse(File.read(ws.file_path))
        expect(data["folders"]).to eq([{ "path" => "." }])
        expect(data["settings"]).to eq({})
      end
    end

    it "creates file with all packages — libs first, then apps, sorted" do
      Dir.mktmpdir("test-workspace") do |dir|
        FileUtils.mkdir_p(File.join(dir, "libs", "billing"))
        FileUtils.mkdir_p(File.join(dir, "libs", "auth"))
        FileUtils.mkdir_p(File.join(dir, "apps", "web"))
        FileUtils.mkdir_p(File.join(dir, "apps", "api"))

        packages = [
          Rwm::Package.new(name: "web", path: File.join(dir, "apps", "web"), type: :app),
          Rwm::Package.new(name: "billing", path: File.join(dir, "libs", "billing"), type: :lib),
          Rwm::Package.new(name: "api", path: File.join(dir, "apps", "api"), type: :app),
          Rwm::Package.new(name: "auth", path: File.join(dir, "libs", "auth"), type: :lib)
        ]

        ws = described_class.new(dir)
        ws.generate(packages)

        data = JSON.parse(File.read(ws.file_path))
        paths = data["folders"].map { |f| f["path"] }
        expect(paths).to eq([".", "libs/auth", "libs/billing", "apps/api", "apps/web"])
      end
    end

    it "preserves top-level keys it does not know about" do
      Dir.mktmpdir("test-workspace") do |dir|
        ws = described_class.new(dir)
        existing = {
          "folders" => [{ "path" => "." }, { "path" => "libs/gone" }],
          "remoteAuthority" => "ssh-remote+devbox",
          "transient" => true
        }
        File.write(ws.file_path, JSON.pretty_generate(existing))

        ws.generate([])

        data = JSON.parse(File.read(ws.file_path))
        expect(data["folders"]).to eq([{ "path" => "." }])
        expect(data["remoteAuthority"]).to eq("ssh-remote+devbox")
        expect(data["transient"]).to be true
      end
    end

    it "preserves existing settings, extensions, launch, and tasks on update" do
      Dir.mktmpdir("test-workspace") do |dir|
        ws = described_class.new(dir)

        existing = {
          "folders" => [{ "path" => "." }],
          "settings" => { "editor.tabSize" => 2 },
          "extensions" => { "recommendations" => ["rebornix.ruby"] },
          "launch" => { "version" => "0.2.0", "configurations" => [] },
          "tasks" => { "version" => "2.0.0", "tasks" => [] }
        }
        File.write(ws.file_path, JSON.pretty_generate(existing))

        FileUtils.mkdir_p(File.join(dir, "libs", "auth"))
        packages = [
          Rwm::Package.new(name: "auth", path: File.join(dir, "libs", "auth"), type: :lib)
        ]

        ws.generate(packages)

        data = JSON.parse(File.read(ws.file_path))
        expect(data["folders"].map { |f| f["path"] }).to eq([".", "libs/auth"])
        expect(data["settings"]).to eq({ "editor.tabSize" => 2 })
        expect(data["extensions"]).to eq({ "recommendations" => ["rebornix.ruby"] })
        expect(data["launch"]).to eq({ "version" => "0.2.0", "configurations" => [] })
        expect(data["tasks"]).to eq({ "version" => "2.0.0", "tasks" => [] })
      end
    end

    it "leaves a file it cannot parse untouched and says so" do
      Dir.mktmpdir("test-workspace") do |dir|
        ws = described_class.new(dir)
        content = %({\n  "folders": [{ "path": "." }],\n  "settings": \n)
        File.write(ws.file_path, content)

        result = nil
        expect { result = ws.generate([]) }.to output(/not valid JSON.*left unchanged/).to_stderr

        expect(result).to be false
        expect(File.read(ws.file_path)).to eq(content)
      end
    end

    it "fills in an empty file" do
      Dir.mktmpdir("test-workspace") do |dir|
        ws = described_class.new(dir)
        File.write(ws.file_path, " \n")

        expect(ws.generate([])).to be true
        expect(JSON.parse(File.read(ws.file_path))["folders"]).to eq([{ "path" => "." }])
      end
    end

    it "accepts trailing commas and keeps the other keys" do
      Dir.mktmpdir("test-workspace") do |dir|
        ws = described_class.new(dir)
        File.write(ws.file_path, %({\n  "folders": [{ "path": "." },],\n  "settings": { "editor.tabSize": 2, },\n}\n))

        expect(ws.generate([])).to be true
        expect(JSON.parse(File.read(ws.file_path))["settings"]).to eq("editor.tabSize" => 2)
      end
    end

    it "leaves a file with comments untouched, because rewriting it would drop them" do
      Dir.mktmpdir("test-workspace") do |dir|
        ws = described_class.new(dir)
        content = %({\n  // editor settings\n  "folders": [{ "path": "." }],\n  "settings": { "editor.tabSize": 2 } /* keep */\n}\n)
        File.write(ws.file_path, content)

        result = nil
        expect { result = ws.generate([]) }.to output(/has comments.*left unchanged/).to_stderr

        expect(result).to be false
        expect(File.read(ws.file_path)).to eq(content)
      end
    end

    it "does not mistake // or /* inside a string for a comment" do
      Dir.mktmpdir("test-workspace") do |dir|
        ws = described_class.new(dir)
        File.write(ws.file_path, %({\n  "folders": [{ "path": "." }],\n  "settings": { "url": "https://example.com/a/*b", "q": "say \\"//\\"" }\n}\n))

        expect(ws.generate([])).to be true
        expect(JSON.parse(File.read(ws.file_path))["settings"]).to eq("url" => "https://example.com/a/*b", "q" => "say \"//\"")
      end
    end

    it "leaves a file that is not valid UTF-8 untouched instead of crashing" do
      Dir.mktmpdir("test-workspace") do |dir|
        ws = described_class.new(dir)
        content = %({"folders": [{"path": "\xFF"}]}\n).b
        File.binwrite(ws.file_path, content)

        result = nil
        expect { result = ws.generate([]) }.to output(/left unchanged/).to_stderr

        expect(result).to be false
        expect(File.binread(ws.file_path)).to eq(content)
      end
    end

    it "leaves a file whose top level is not an object untouched" do
      Dir.mktmpdir("test-workspace") do |dir|
        ws = described_class.new(dir)
        File.write(ws.file_path, "[]\n")

        result = nil
        expect { result = ws.generate([]) }.to output(/left unchanged/).to_stderr

        expect(result).to be false
        expect(File.read(ws.file_path)).to eq("[]\n")
      end
    end
  end
end
