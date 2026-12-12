# frozen_string_literal: true

require "spec_helper"

RSpec.describe Rwm::AffectedDetector do
  # Helper: set up a git repo with an initial commit, then make changes on a branch
  def setup_git_workspace(dir, packages:, changed_files: {})
    create_fixture_workspace(dir, packages: packages)

    # Initial commit on main
    system("git", "-C", dir, "add", ".", out: File::NULL, err: File::NULL)
    system("git", "-C", dir, "-c", "user.name=Test", "-c", "user.email=test@test.com",
           "commit", "-m", "initial", "--no-gpg-sign", out: File::NULL, err: File::NULL)

    # Create a feature branch and make changes
    system("git", "-C", dir, "checkout", "-b", "feature", out: File::NULL, err: File::NULL)

    changed_files.each do |path, content|
      full_path = File.join(dir, path)
      FileUtils.mkdir_p(File.dirname(full_path))
      File.write(full_path, content)
    end

    unless changed_files.empty?
      system("git", "-C", dir, "add", ".", out: File::NULL, err: File::NULL)
      system("git", "-C", dir, "-c", "user.name=Test", "-c", "user.email=test@test.com",
             "commit", "-m", "changes", "--no-gpg-sign", out: File::NULL, err: File::NULL)
    end
  end

  describe "#base_branch" do
    it "detects main as base branch" do
      Dir.mktmpdir do |dir|
        setup_git_workspace(dir, packages: { auth: { type: :lib } })

        workspace = Rwm::Workspace.find(dir)
        graph = Rwm::DependencyGraph.build(workspace)
        detector = described_class.new(workspace, graph)

        expect(detector.base_branch).to eq("main")
      end
    end

    it "uses provided base_branch and skips auto-detection" do
      Dir.mktmpdir do |dir|
        setup_git_workspace(dir, packages: { auth: { type: :lib } })
        # Create the develop branch so it's a valid ref
        system("git", "-C", dir, "branch", "develop", out: File::NULL, err: File::NULL)

        workspace = Rwm::Workspace.find(dir)
        graph = Rwm::DependencyGraph.build(workspace)
        detector = described_class.new(workspace, graph, base_branch: "develop")

        expect(detector.base_branch).to eq("develop")
      end
    end

    it "raises when provided base_branch does not exist" do
      Dir.mktmpdir do |dir|
        setup_git_workspace(dir, packages: { auth: { type: :lib } })

        workspace = Rwm::Workspace.find(dir)
        graph = Rwm::DependencyGraph.build(workspace)

        expect {
          described_class.new(workspace, graph, base_branch: "nonexistent")
        }.to raise_error(Rwm::InvalidBaseRefError, /Base ref 'nonexistent' does not exist/)
      end
    end

    it "raises when the auto-detected base ref does not exist (instead of silently reporting nothing)" do
      Dir.mktmpdir do |dir|
        setup_git_workspace(dir,
          packages: { auth: { type: :lib } },
          changed_files: { "libs/auth/lib/auth.rb" => "module Auth; CHANGED = 1; end" }
        )
        # Remove main/master so the auto-detect fallback ("main") is unreachable —
        # mirrors a shallow CI clone, a fork PR, or a non-main default branch.
        system("git", "-C", dir, "branch", "-m", "main", "trunk", out: File::NULL, err: File::NULL)

        workspace = Rwm::Workspace.find(dir)
        graph = Rwm::DependencyGraph.build(workspace)

        expect {
          described_class.new(workspace, graph)
        }.to raise_error(Rwm::InvalidBaseRefError, /main/)
      end
    end

    it "points to --base origin/main when there is no local main but origin/main exists" do
      Dir.mktmpdir do |dir|
        setup_git_workspace(dir,
          packages: { auth: { type: :lib } },
          changed_files: { "libs/auth/lib/auth.rb" => "module Auth; CHANGED = 1; end" }
        )
        system("git", "-C", dir, "update-ref", "refs/remotes/origin/main", "main", out: File::NULL, err: File::NULL)
        system("git", "-C", dir, "branch", "-D", "main", out: File::NULL, err: File::NULL)

        workspace = Rwm::Workspace.find(dir)
        graph = Rwm::DependencyGraph.build(workspace)

        expect { described_class.new(workspace, graph) }.to raise_error(Rwm::InvalidBaseRefError) do |error|
          expect(error.message).to include("--base origin/main")
          expect(error.message).to include("docs/affected-detection.md")
        end
      end
    end

    it "falls back to master when symbolic-ref fails and master exists" do
      Dir.mktmpdir do |dir|
        setup_git_workspace(dir, packages: { auth: { type: :lib } })
        # Rename main to master
        system("git", "-C", dir, "branch", "-m", "main", "master", out: File::NULL, err: File::NULL)
        system("git", "-C", dir, "checkout", "-b", "feature", out: File::NULL, err: File::NULL)

        workspace = Rwm::Workspace.find(dir)
        graph = Rwm::DependencyGraph.build(workspace)
        detector = described_class.new(workspace, graph)

        expect(detector.base_branch).to eq("master")
      end
    end

    it "defaults to main when all detection methods fail" do
      Dir.mktmpdir do |dir|
        setup_git_workspace(dir, packages: { auth: { type: :lib } })

        workspace = Rwm::Workspace.find(dir)
        graph = Rwm::DependencyGraph.build(workspace)

        fail_status = instance_double(Process::Status, success?: false)
        allow(Open3).to receive(:capture3).and_call_original
        allow(Open3).to receive(:capture3).with("git", "-C", workspace.root, "symbolic-ref", "refs/remotes/origin/HEAD")
          .and_return(["", "", fail_status])
        allow(Open3).to receive(:capture3).with("git", "-C", workspace.root, "branch", "--list", "main", "master")
          .and_return(["", "", fail_status])

        detector = described_class.new(workspace, graph)
        expect(detector.base_branch).to eq("main")
      end
    end

    it "extracts branch from symbolic-ref when available" do
      Dir.mktmpdir do |dir|
        setup_git_workspace(dir, packages: { auth: { type: :lib } })
        # origin/HEAD points at develop, so develop must be a real ref to pass validation
        system("git", "-C", dir, "branch", "develop", out: File::NULL, err: File::NULL)

        workspace = Rwm::Workspace.find(dir)
        graph = Rwm::DependencyGraph.build(workspace)

        ok_status = instance_double(Process::Status, success?: true)
        allow(Open3).to receive(:capture3).and_call_original
        allow(Open3).to receive(:capture3).with("git", "-C", workspace.root, "symbolic-ref", "refs/remotes/origin/HEAD")
          .and_return(["refs/remotes/origin/develop\n", "", ok_status])

        detector = described_class.new(workspace, graph)
        expect(detector.base_branch).to eq("develop")
      end
    end

    it "falls through when symbolic-ref succeeds but returns empty" do
      Dir.mktmpdir do |dir|
        setup_git_workspace(dir, packages: { auth: { type: :lib } })

        workspace = Rwm::Workspace.find(dir)
        graph = Rwm::DependencyGraph.build(workspace)

        ok_status = instance_double(Process::Status, success?: true)
        allow(Open3).to receive(:capture3).and_call_original
        allow(Open3).to receive(:capture3).with("git", "-C", workspace.root, "symbolic-ref", "refs/remotes/origin/HEAD")
          .and_return(["\n", "", ok_status])
        allow(Open3).to receive(:capture3).with("git", "-C", workspace.root, "branch", "--list", "main", "master")
          .and_return(["  main\n", "", ok_status])

        detector = described_class.new(workspace, graph)
        expect(detector.base_branch).to eq("main")
      end
    end

    it "falls back to main when branch --list returns neither main nor master" do
      Dir.mktmpdir do |dir|
        setup_git_workspace(dir, packages: { auth: { type: :lib } })

        workspace = Rwm::Workspace.find(dir)
        graph = Rwm::DependencyGraph.build(workspace)

        fail_status = instance_double(Process::Status, success?: false)
        ok_status = instance_double(Process::Status, success?: true)
        allow(Open3).to receive(:capture3).and_call_original
        allow(Open3).to receive(:capture3).with("git", "-C", workspace.root, "symbolic-ref", "refs/remotes/origin/HEAD")
          .and_return(["", "", fail_status])
        allow(Open3).to receive(:capture3).with("git", "-C", workspace.root, "branch", "--list", "main", "master")
          .and_return(["  develop\n", "", ok_status])

        detector = described_class.new(workspace, graph)
        expect(detector.base_branch).to eq("main")
      end
    end
  end

  describe "#affected_packages" do
    it "detects directly changed packages" do
      Dir.mktmpdir do |dir|
        setup_git_workspace(dir,
          packages: {
            auth: { type: :lib },
            billing: { type: :lib }
          },
          changed_files: {
            "libs/auth/lib/auth.rb" => "module Auth; end # changed"
          }
        )

        workspace = Rwm::Workspace.find(dir)
        graph = Rwm::DependencyGraph.build(workspace)
        detector = described_class.new(workspace, graph)

        affected = detector.affected_packages
        expect(affected.map(&:name)).to include("auth")
        expect(affected.map(&:name)).not_to include("billing")
      end
    end

    it "includes transitive dependents" do
      Dir.mktmpdir do |dir|
        setup_git_workspace(dir,
          packages: {
            auth: { type: :lib },
            billing: { type: :lib, deps: [:auth] },
            api: { type: :app, deps: [:billing] }
          },
          changed_files: {
            "libs/auth/lib/auth.rb" => "module Auth; end # changed"
          }
        )

        workspace = Rwm::Workspace.find(dir)
        graph = Rwm::DependencyGraph.build(workspace)
        detector = described_class.new(workspace, graph)

        affected = detector.affected_packages
        expect(affected.map(&:name)).to contain_exactly("auth", "billing", "api")
      end
    end

    it "returns all packages when significant root-level files change" do
      Dir.mktmpdir do |dir|
        setup_git_workspace(dir,
          packages: {
            auth: { type: :lib },
            billing: { type: :lib }
          },
          changed_files: {
            "Gemfile" => "# Changed"
          }
        )

        workspace = Rwm::Workspace.find(dir)
        graph = Rwm::DependencyGraph.build(workspace)
        detector = described_class.new(workspace, graph)

        affected = detector.affected_packages
        expect(affected.map(&:name)).to contain_exactly("auth", "billing")
      end
    end

    it "ignores README.md via default *.md pattern" do
      Dir.mktmpdir do |dir|
        setup_git_workspace(dir,
          packages: {
            auth: { type: :lib },
            billing: { type: :lib }
          },
          changed_files: {
            "README.md" => "# Changed"
          }
        )

        workspace = Rwm::Workspace.find(dir)
        graph = Rwm::DependencyGraph.build(workspace)
        detector = described_class.new(workspace, graph)

        affected = detector.affected_packages
        expect(affected).to be_empty
      end
    end

    it "ignores .github/workflows/ci.yml via default .github/** pattern" do
      Dir.mktmpdir do |dir|
        setup_git_workspace(dir,
          packages: {
            auth: { type: :lib }
          },
          changed_files: {
            ".github/workflows/ci.yml" => "name: CI"
          }
        )

        workspace = Rwm::Workspace.find(dir)
        graph = Rwm::DependencyGraph.build(workspace)
        detector = described_class.new(workspace, graph)

        affected = detector.affected_packages
        expect(affected).to be_empty
      end
    end

    it "respects custom patterns from .rwm/affected_ignore" do
      Dir.mktmpdir do |dir|
        setup_git_workspace(dir,
          packages: {
            auth: { type: :lib }
          },
          changed_files: {
            "Makefile" => "all: build"
          }
        )

        # Add custom ignore pattern
        rwm_dir = File.join(dir, ".rwm")
        FileUtils.mkdir_p(rwm_dir)
        File.write(File.join(rwm_dir, "affected_ignore"), "Makefile\n# comment\n\n")
        system("git", "-C", dir, "add", ".rwm/affected_ignore", out: File::NULL, err: File::NULL)
        system("git", "-C", dir, "-c", "user.name=Test", "-c", "user.email=test@test.com",
               "commit", "--amend", "--no-edit", "--no-gpg-sign", out: File::NULL, err: File::NULL)

        workspace = Rwm::Workspace.find(dir)
        graph = Rwm::DependencyGraph.build(workspace)
        detector = described_class.new(workspace, graph)

        affected = detector.affected_packages
        expect(affected).to be_empty
      end
    end

    it "marks all packages affected when any root file is significant" do
      Dir.mktmpdir do |dir|
        setup_git_workspace(dir,
          packages: {
            auth: { type: :lib },
            billing: { type: :lib }
          },
          changed_files: {
            "README.md" => "# ignored",
            "Gemfile" => "# significant"
          }
        )

        workspace = Rwm::Workspace.find(dir)
        graph = Rwm::DependencyGraph.build(workspace)
        detector = described_class.new(workspace, graph)

        affected = detector.affected_packages
        expect(affected.map(&:name)).to contain_exactly("auth", "billing")
      end
    end

    it "detects staged but uncommitted changes" do
      Dir.mktmpdir do |dir|
        setup_git_workspace(dir,
          packages: {
            auth: { type: :lib },
            billing: { type: :lib }
          },
          changed_files: {}
        )

        # Make a staged change without committing
        File.write(File.join(dir, "libs/auth/lib/auth.rb"), "module Auth; end # staged")
        system("git", "-C", dir, "add", "libs/auth/lib/auth.rb", out: File::NULL, err: File::NULL)

        workspace = Rwm::Workspace.find(dir)
        graph = Rwm::DependencyGraph.build(workspace)
        detector = described_class.new(workspace, graph)

        affected = detector.affected_packages
        expect(affected.map(&:name)).to include("auth")
        expect(affected.map(&:name)).not_to include("billing")
      end
    end

    it "detects unstaged working directory changes" do
      Dir.mktmpdir do |dir|
        setup_git_workspace(dir,
          packages: {
            auth: { type: :lib },
            billing: { type: :lib }
          },
          changed_files: {}
        )

        # Make an unstaged change
        File.write(File.join(dir, "libs/billing/lib/billing.rb"), "module Billing; end # dirty")

        workspace = Rwm::Workspace.find(dir)
        graph = Rwm::DependencyGraph.build(workspace)
        detector = described_class.new(workspace, graph)

        affected = detector.affected_packages
        expect(affected.map(&:name)).to include("billing")
        expect(affected.map(&:name)).not_to include("auth")
      end
    end

    def affected_names(dir, **opts)
      workspace = Rwm::Workspace.find(dir)
      graph = Rwm::DependencyGraph.build(workspace)
      described_class.new(workspace, graph, **opts).affected_packages.map(&:name)
    end

    def clean_two_package_workspace(dir)
      setup_git_workspace(dir,
        packages: { auth: { type: :lib }, billing: { type: :lib } },
        changed_files: {}
      )
    end

    it "detects an untracked file inside a package" do
      Dir.mktmpdir do |dir|
        clean_two_package_workspace(dir)
        File.write(File.join(dir, "libs/billing/lib/new_file.rb"), "raise 'new'")

        expect(affected_names(dir)).to eq(["billing"])
      end
    end

    it "treats an untracked root file as a root-level change" do
      Dir.mktmpdir do |dir|
        clean_two_package_workspace(dir)
        File.write(File.join(dir, "shared_config.yml"), "key: value")

        expect(affected_names(dir)).to contain_exactly("auth", "billing")
      end
    end

    it "does not count untracked files that git ignores" do
      Dir.mktmpdir do |dir|
        setup_git_workspace(dir,
          packages: { auth: { type: :lib }, billing: { type: :lib } },
          changed_files: { "libs/billing/.gitignore" => "tmp/\n" }
        )
        FileUtils.mkdir_p(File.join(dir, "libs/billing/tmp"))
        File.write(File.join(dir, "libs/billing/tmp/scratch.log"), "noise")

        expect(affected_names(dir, base_branch: "feature")).to be_empty
      end
    end

    it "maps an untracked file with a non-ASCII name to its own package" do
      Dir.mktmpdir do |dir|
        clean_two_package_workspace(dir)
        File.write(File.join(dir, "libs/billing/lib/café.rb"), "raise 'new'")

        expect(affected_names(dir)).to eq(["billing"])
      end
    end

    it "maps a committed file with a non-ASCII name to its own package" do
      Dir.mktmpdir do |dir|
        setup_git_workspace(dir,
          packages: { auth: { type: :lib }, billing: { type: :lib } },
          changed_files: { "libs/billing/lib/café.rb" => "module Cafe; end" }
        )

        expect(affected_names(dir)).to eq(["billing"])
      end
    end

    context "when a file moves from one package to another" do
      def move_auth_file_to_billing(dir)
        system("git", "-C", dir, "mv", "libs/auth/lib/auth.rb", "libs/billing/lib/moved.rb",
               out: File::NULL, err: File::NULL)
      end

      def commit_all(dir)
        system("git", "-C", dir, "-c", "user.name=Test", "-c", "user.email=test@test.com",
               "commit", "-qm", "move", "--no-gpg-sign", out: File::NULL, err: File::NULL)
      end

      it "marks both packages affected when the move is committed" do
        Dir.mktmpdir do |dir|
          clean_two_package_workspace(dir)
          move_auth_file_to_billing(dir)
          commit_all(dir)

          expect(affected_names(dir, committed_only: true)).to contain_exactly("auth", "billing")
        end
      end

      it "marks both packages affected when the move is staged" do
        Dir.mktmpdir do |dir|
          clean_two_package_workspace(dir)
          move_auth_file_to_billing(dir)

          expect(affected_names(dir)).to contain_exactly("auth", "billing")
        end
      end

      it "marks both packages affected when the user has diff.renames set to copies" do
        Dir.mktmpdir do |dir|
          clean_two_package_workspace(dir)
          system("git", "-C", dir, "config", "diff.renames", "copies")
          move_auth_file_to_billing(dir)
          commit_all(dir)

          expect(affected_names(dir, committed_only: true)).to contain_exactly("auth", "billing")
        end
      end
    end

    context "when the locale encoding is US-ASCII (LC_ALL=C)" do
      it "maps an untracked non-ASCII file name to its package" do
        Dir.mktmpdir do |dir|
          clean_two_package_workspace(dir)
          File.write(File.join(dir, "libs/billing/lib/café.rb"), "x")

          expect(with_c_locale_encoding { affected_names(dir) }).to eq(["billing"])
        end
      end

      it "maps a committed non-ASCII file name to its package" do
        Dir.mktmpdir do |dir|
          setup_git_workspace(dir,
            packages: { auth: { type: :lib }, billing: { type: :lib } },
            changed_files: { "libs/billing/lib/café.rb" => "x" }
          )

          expect(with_c_locale_encoding { affected_names(dir, committed_only: true) }).to eq(["billing"])
        end
      end

      it "works in a workspace whose path is not ASCII" do
        Dir.mktmpdir do |tmp|
          dir = File.join(tmp, "dépôt")
          FileUtils.mkdir_p(dir)
          clean_two_package_workspace(dir)
          File.write(File.join(dir, "libs/billing/lib/new.rb"), "x")

          expect(with_c_locale_encoding { affected_names(dir) }).to eq(["billing"])
        end
      end
    end

    it "ignores a .code-workspace file at the root" do
      Dir.mktmpdir do |dir|
        clean_two_package_workspace(dir)
        File.write(File.join(dir, "project.code-workspace"), "{}")

        expect(affected_names(dir)).to be_empty
      end
    end

    it "returns empty when nothing changed" do
      Dir.mktmpdir do |dir|
        setup_git_workspace(dir,
          packages: { auth: { type: :lib } },
          changed_files: {}
        )

        workspace = Rwm::Workspace.find(dir)
        graph = Rwm::DependencyGraph.build(workspace)
        detector = described_class.new(workspace, graph)

        affected = detector.affected_packages
        expect(affected).to be_empty
      end
    end
  end

  describe "git diff failure handling" do
    it "raises when the base diff fails even though the base ref resolves (shallow clone, missing merge-base)" do
      Dir.mktmpdir do |dir|
        setup_git_workspace(dir,
          packages: { auth: { type: :lib } },
          changed_files: {}
        )

        workspace = Rwm::Workspace.find(dir)
        graph = Rwm::DependencyGraph.build(workspace)

        # base ("main") resolves fine, so the ref check passes — but the base diff
        # itself fails, as in a shallow clone whose merge-base is below the boundary.
        fail_status = instance_double(Process::Status, success?: false)
        allow(Open3).to receive(:capture3).and_call_original
        allow(Open3).to receive(:capture3).with("git", "-C", workspace.root, "diff", "--name-only", "--no-renames", "-z", "main...HEAD")
          .and_return(["", "fatal: no merge base", fail_status])

        detector = described_class.new(workspace, graph)
        expect { detector.affected_packages }.to raise_error(Rwm::InvalidBaseRefError, /main/)
      end
    end

    it "suggests a fetch command that is valid whatever form the base ref takes" do
      Dir.mktmpdir do |dir|
        setup_git_workspace(dir,
          packages: { auth: { type: :lib } },
          changed_files: {}
        )

        workspace = Rwm::Workspace.find(dir)
        graph = Rwm::DependencyGraph.build(workspace)

        fail_status = instance_double(Process::Status, success?: false)
        allow(Open3).to receive(:capture3).and_call_original
        allow(Open3).to receive(:capture3).with("git", "-C", workspace.root, "diff", "--name-only", "--no-renames", "-z", "refs/heads/main...HEAD")
          .and_return(["", "fatal: no merge base", fail_status])

        detector = described_class.new(workspace, graph, base_branch: "refs/heads/main")
        expect { detector.affected_packages }.to raise_error(Rwm::InvalidBaseRefError) do |error|
          expect(error.message).to include("`git fetch --unshallow`")
          expect(error.message).to include("fetch-depth: 0")
          expect(error.message).not_to include("git fetch origin refs/heads/main")
        end
      end
    end

    it "stays graceful when only the working-tree (staged/unstaged) diffs fail" do
      Dir.mktmpdir do |dir|
        setup_git_workspace(dir,
          packages: { auth: { type: :lib } },
          changed_files: {}
        )

        workspace = Rwm::Workspace.find(dir)
        graph = Rwm::DependencyGraph.build(workspace)

        ok_status   = instance_double(Process::Status, success?: true)
        fail_status = instance_double(Process::Status, success?: false)
        allow(Open3).to receive(:capture3).and_call_original
        # Base diff succeeds (no committed changes); the working-tree diffs fail —
        # that stays graceful (empty), unlike a base-diff failure.
        allow(Open3).to receive(:capture3).with("git", "-C", workspace.root, "diff", "--name-only", "--no-renames", "-z", "main...HEAD")
          .and_return(["", "", ok_status])
        allow(Open3).to receive(:capture3).with("git", "-C", workspace.root, "diff", "--name-only", "--no-renames", "-z", "--cached")
          .and_return(["", "error", fail_status])
        allow(Open3).to receive(:capture3).with("git", "-C", workspace.root, "diff", "--name-only", "--no-renames", "-z")
          .and_return(["", "error", fail_status])

        detector = described_class.new(workspace, graph)
        expect(detector.affected_packages).to be_empty
      end
    end
  end

  describe "committed_only mode" do
    it "ignores staged and unstaged changes" do
      Dir.mktmpdir do |dir|
        setup_git_workspace(dir,
          packages: {
            auth: { type: :lib },
            billing: { type: :lib }
          },
          changed_files: {}
        )

        # Make staged and unstaged changes
        File.write(File.join(dir, "libs/auth/lib/auth.rb"), "module Auth; end # staged")
        system("git", "-C", dir, "add", "libs/auth/lib/auth.rb", out: File::NULL, err: File::NULL)
        File.write(File.join(dir, "libs/billing/lib/billing.rb"), "module Billing; end # dirty")

        workspace = Rwm::Workspace.find(dir)
        graph = Rwm::DependencyGraph.build(workspace)
        detector = described_class.new(workspace, graph, committed_only: true)

        affected = detector.affected_packages
        expect(affected).to be_empty
      end
    end

    it "ignores untracked files" do
      Dir.mktmpdir do |dir|
        setup_git_workspace(dir,
          packages: { auth: { type: :lib } },
          changed_files: {}
        )
        File.write(File.join(dir, "libs/auth/lib/new_file.rb"), "raise 'new'")

        workspace = Rwm::Workspace.find(dir)
        graph = Rwm::DependencyGraph.build(workspace)
        detector = described_class.new(workspace, graph, committed_only: true)

        expect(detector.affected_packages).to be_empty
      end
    end
  end

  describe "#directly_changed_packages" do
    it "returns only directly changed packages without dependents" do
      Dir.mktmpdir do |dir|
        setup_git_workspace(dir,
          packages: {
            auth: { type: :lib },
            billing: { type: :lib, deps: [:auth] }
          },
          changed_files: {
            "libs/auth/lib/auth.rb" => "module Auth; end # changed"
          }
        )

        workspace = Rwm::Workspace.find(dir)
        graph = Rwm::DependencyGraph.build(workspace)
        detector = described_class.new(workspace, graph)

        changed = detector.directly_changed_packages
        expect(changed.map(&:name)).to eq(["auth"])
      end
    end
  end
end
