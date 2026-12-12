# frozen_string_literal: true

require "spec_helper"
require "open3"

RSpec.describe "Shell completions" do
  completions_dir = File.expand_path("../../completions", __dir__)

  # Each driver stubs the completion framework (bash-completion's
  # _init_completion, zsh's compsys helpers), completes `rwm info <TAB>` and
  # prints the candidates one per line.
  drivers = {
    "bash" => {
      script: File.join(completions_dir, "rwm.bash"),
      code: <<~'BASH'
        _init_completion() { cur="${COMP_WORDS[COMP_CWORD]}"; prev="${COMP_WORDS[COMP_CWORD-1]}"; words=("${COMP_WORDS[@]}"); cword=$COMP_CWORD; }
        source "$1"
        COMP_WORDS=(rwm info "")
        COMP_CWORD=2
        _rwm
        printf '%s\n' "${COMPREPLY[@]}"
      BASH
    },
    # As on a stock bash (macOS, minimal images): no bash-completion package.
    "bash without bash-completion" => {
      shell: "bash",
      script: File.join(completions_dir, "rwm.bash"),
      code: <<~'BASH'
        source "$1"
        COMP_WORDS=(rwm info "")
        COMP_CWORD=2
        _rwm
        printf '%s\n' "${COMPREPLY[@]}"
      BASH
    },
    "zsh" => {
      script: File.join(completions_dir, "_rwm"),
      code: <<~'ZSH'
        _describe() { print -l -- "${(@P)2}" }
        _arguments() { : }
        _message() { : }
        CURRENT=3
        words=(rwm info "")
        source "$1"
      ZSH
    },
  }

  def complete_packages(shell, driver, cwd)
    out, err, status = Open3.capture3(shell, "-c", driver[:code], shell, driver[:script], chdir: cwd)
    raise "#{shell} completion failed: #{err}" unless status.success?

    out.split("\n").reject(&:empty?).sort
  end

  def add_package_dir(root, name)
    dir = File.join(root, "libs", name)
    FileUtils.mkdir_p(dir)
    File.write(File.join(dir, "Gemfile"), "")
  end

  it "offers only the bash package names that start with what was typed" do
    skip "bash is not installed" unless system("which", "bash", out: File::NULL, err: File::NULL)

    Dir.mktmpdir do |dir|
      create_fixture_workspace(dir, packages: { auth: { type: :lib }, api: { type: :app }, billing: { type: :lib } })
      code = drivers["bash"][:code].sub(%(COMP_WORDS=(rwm info "")), %(COMP_WORDS=(rwm info "a")))

      expect(complete_packages("bash", { script: drivers["bash"][:script], code: code }, dir)).to eq(%w[api auth])
    end
  end

  # Without bash-completion, bash splits --base=main at the = (COMP_WORDBREAKS),
  # as COMP_WORDS shows here; the words must be joined back to count positionals.
  it "offers packages after --base=REF without bash-completion" do
    skip "bash is not installed" unless system("which", "bash", out: File::NULL, err: File::NULL)

    Dir.mktmpdir do |dir|
      create_fixture_workspace(dir, packages: { auth: { type: :lib } })
      driver = drivers["bash without bash-completion"]
      code = driver[:code].sub("COMP_WORDS=(rwm info \"\")\nCOMP_CWORD=2", "COMP_WORDS=(rwm run --base = main spec \"\")\nCOMP_CWORD=6")

      expect(complete_packages("bash", { script: driver[:script], code: code }, dir)).to eq(%w[auth])
    end
  end

  drivers.each do |name, driver|
    shell = driver.fetch(:shell, name)

    describe name do
      before do
        skip "#{shell} is not installed" unless system("which", shell, out: File::NULL, err: File::NULL)
      end

      it "offers the workspace's package names" do
        Dir.mktmpdir do |dir|
          create_fixture_workspace(dir, packages: { auth: { type: :lib }, api: { type: :app } })
          add_package_dir(dir, "my-lib")

          expect(complete_packages(shell, driver, dir)).to eq(%w[api auth my-lib])
        end
      end

      it "finds the workspace from a subdirectory" do
        Dir.mktmpdir do |dir|
          create_fixture_workspace(dir, packages: { auth: { type: :lib } })

          expect(complete_packages(shell, driver, File.join(dir, "libs", "auth", "lib"))).to eq(%w[auth])
        end
      end

      it "neither runs nor offers a package directory name that holds shell syntax" do
        Dir.mktmpdir do |dir|
          create_fixture_workspace(dir, packages: { auth: { type: :lib } })
          add_package_dir(dir, "$(touch${IFS}pwned)")
          add_package_dir(dir, ".hidden")
          add_package_dir(dir, "-rf")

          expect(complete_packages(shell, driver, dir)).to eq(%w[auth])
          expect(File.exist?(File.join(dir, "pwned"))).to be false
        end
      end

      it "does not treat a parent holding an empty .git directory as a workspace" do
        Dir.mktmpdir do |shared|
          FileUtils.mkdir_p(File.join(shared, ".git"))
          add_package_dir(shared, "planted")
          cwd = File.join(shared, "review")
          FileUtils.mkdir_p(cwd)

          expect(complete_packages(shell, driver, cwd)).to eq([])
        end
      end
    end
  end
end
