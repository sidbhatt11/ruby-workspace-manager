# frozen_string_literal: true

require_relative "e2e_helper"

# The documented integrations outside rwm's own commands: VSCode workspaces
# (docs/command-reference.md), Bundler run from outside the repository
# (docs/getting-started.md) and the shell completion setup
# (docs/command-reference.md), each done the way the docs say.
RSpec.describe "documented integrations" do
  before(:all) do
    @dir = new_repo("acme")
    expect_ok(rwm("init", "--vscode", dir: @dir))
    expect_ok(rwm("new", "lib", "core", dir: @dir))
    expect_ok(rwm("new", "lib", "auth", dir: @dir))
    expect_ok(rwm("new", "app", "web", dir: @dir))
    { "libs/auth/Gemfile" => "core", "apps/web/Gemfile" => "auth" }.each do |gemfile, lib|
      file = File.join(@dir, gemfile)
      File.write(file, File.read(file).sub('# rwm_lib "some_dependency"', %(rwm_lib "#{lib}")))
    end
    write(File.join(@dir, "libs", "core", "lib", "core.rb"), "module Core\n  def self.answer = 42\nend\n")
    write(File.join(@dir, "libs", "auth", "lib", "auth.rb"), %(require "core"\n\nmodule Auth\n  def self.answer = Core.answer\nend\n))
    expect_ok(rwm("bootstrap", dir: @dir))
  end

  def workspace_file = File.join(@dir, "#{File.basename(@dir)}.code-workspace")

  describe "VSCode" do
    it "rwm new and bootstrap keep the folder list in step with the packages" do
      folders = JSON.parse(File.read(workspace_file))["folders"].map { |f| f["path"] }

      expect(folders).to eq([".", "libs/auth", "libs/core", "apps/web"])
    end

    it "rewrites only the folder list, keeping every other key" do
      data = JSON.parse(File.read(workspace_file)).merge("settings" => { "editor.tabSize" => 2 })
      File.write(workspace_file, JSON.pretty_generate(data))
      expect_ok(rwm("new", "lib", "billing", dir: @dir))

      updated = JSON.parse(File.read(workspace_file))
      expect(updated["settings"]).to eq("editor.tabSize" => 2)
      expect(updated["folders"].map { |f| f["path"] }).to include("libs/billing")
    end

    it "leaves a file with comments unchanged and warns" do
      text = %({\n  // mine\n  "folders": []\n}\n)
      File.write(workspace_file, text)

      result = expect_ok(rwm("bootstrap", dir: @dir))

      expect(File.read(workspace_file)).to eq(text)
      expect(result.err).to include("left unchanged")
    end
  end

  describe "Bundler run from outside the repository" do
    it "resolves rwm_lib, transitive libraries included, with BUNDLE_GEMFILE pointing in" do
      script = %(require "auth"; require "core"; puts [Auth.answer, Core.answer].join(","))
      result = E2E.run("env", "BUNDLE_GEMFILE=#{File.join(@dir, "apps", "web", "Gemfile")}",
                       "bundle", "exec", "ruby", "-e", script, dir: E2E.home)

      expect(result.success?).to be(true), result.to_s
      expect(result.out).to eq("42,42\n")
    end
  end

  describe "the Rails helpers (docs/rails-integration.md), in a plain Bundler-set-up process" do
    def in_web(script)
      E2E.run("bundle", "exec", "ruby", "-e", script, dir: File.join(@dir, "apps", "web"))
    end

    it "Rwm.require_libs loads every library the Gemfile resolved, transitive ones included" do
      pending "#60: require_libs calls Rwm.debug, which rwm/rails does not load"
      result = in_web(%(require "rwm/rails"; Rwm.require_libs; puts [Auth.answer, Core.answer].join(",")))

      expect(result.success?).to be(true), result.to_s
      expect(result.out).to eq("42,42\n")
    end

    it "Rwm.lib_path gives a library's absolute lib directory" do
      result = in_web(%(require "rwm/rails"; puts Rwm.lib_path("auth")))

      expect(result.success?).to be(true), result.to_s
      expect(result.out).to eq("#{File.join(@dir, "libs", "auth", "lib")}\n")
    end
  end

  describe "shell completions, set up as documented" do
    it "bash: the source line completes package names" do
      pending "#59: _rwm needs _init_completion from the bash-completion package"
      script = <<~BASH
        source "$(gem contents ruby_workspace_manager | grep rwm.bash)"
        cd #{@dir}
        COMP_WORDS=(rwm info a); COMP_CWORD=2; COMP_LINE="rwm info a"; COMP_POINT=${#COMP_LINE}
        _rwm
        echo "${COMPREPLY[@]}"
      BASH
      result = E2E.run("bash", "-c", script, dir: @dir)

      expect(result.success?).to be(true), result.to_s
      expect(result.out.split).to eq(["auth"])
    end

    it "zsh: the fpath and compinit lines register a completion for rwm" do
      skip "zsh is not installed" unless system("which zsh > /dev/null 2>&1")
      pending "#59: compinit only registers files named _*, and the script is rwm.zsh"

      script = <<~ZSH
        fpath=($(gem contents ruby_workspace_manager | grep completions/rwm.zsh | xargs dirname) $fpath)
        autoload -Uz compinit && compinit -u -d #{File.join(E2E.home, "zcompdump")}
        print -r -- "${_comps[rwm]:-none}"
      ZSH
      result = E2E.run("zsh", "-f", "-c", script, dir: @dir)

      expect(result.success?).to be(true), result.to_s
      expect(result.out.strip).to eq("_rwm")
    end
  end
end
