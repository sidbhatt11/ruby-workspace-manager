# frozen_string_literal: true

require_relative "rwm/version"
require_relative "rwm/errors"

module Rwm
  @verbose = false

  def self.verbose?
    @verbose
  end

  def self.verbose=(value)
    @verbose = value
  end

  def self.debug(msg)
    $stderr.puts "[rwm debug] #{msg}" if @verbose
  end

  # Environment hash that points BUNDLE_GEMFILE at a specific directory's Gemfile.
  # Pass as the first argument to Open3.capture3 or system() when spawning
  # bundle commands in package directories, so the child process resolves
  # against the package's Gemfile instead of inheriting the root's.
  # BUNDLE_LOCKFILE is unset because Bundler 4 exports it: left inherited, the
  # child would pair the package's Gemfile with the parent's lockfile.
  def self.bundle_env(dir)
    { "BUNDLE_GEMFILE" => File.join(dir, "Gemfile"), "BUNDLE_LOCKFILE" => nil }
  end

  # Subprocess output is tagged with the locale's encoding, which is US-ASCII
  # under LC_ALL=C, and string operations then reject UTF-8 bytes. git emits
  # paths as raw bytes, so read them as UTF-8.
  def self.utf8(output)
    output.dup.force_encoding(Encoding::UTF_8)
  end

  # Splits NUL-separated git output (-z) without raising on names that are not
  # valid UTF-8.
  def self.nul_split(output)
    output.b.split("\0").map { |path| utf8(path) }
  end

  autoload :Workspace,         "rwm/workspace"
  autoload :Package,           "rwm/package"
  autoload :GemfileParser,     "rwm/gemfile_parser"
  autoload :DependencyGraph,   "rwm/dependency_graph"
  autoload :ConventionChecker, "rwm/convention_checker"
  autoload :TaskRunner,        "rwm/task_runner"
  autoload :AffectedDetector,  "rwm/affected_detector"
  autoload :TaskCache,         "rwm/task_cache"
  autoload :TaskProbe,         "rwm/task_probe"
  autoload :Subprocess,        "rwm/subprocess"
  autoload :GitHooks,          "rwm/git_hooks"
  autoload :Overcommit,        "rwm/overcommit"
  autoload :VscodeWorkspace,   "rwm/vscode_workspace"
  autoload :CLI,               "rwm/cli"
end
