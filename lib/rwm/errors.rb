# frozen_string_literal: true

module Rwm
  # Exit codes are a compatibility contract from 1.0; see docs/command-reference.md.
  class Error < StandardError
    EXIT_CODE = 1
  end

  class UsageError < Error
    EXIT_CODE = 2
  end

  class WorkspaceNotFoundError < Error
    def initialize
      super("Not a git repository. rwm uses the git root as the workspace root. Run `git init` first, then `rwm init`.")
    end
  end

  class CycleError < Error
    EXIT_CODE = 3

    attr_reader :cycles

    # "a → b → a": the members in order, closed back to the first.
    def self.describe(cycle)
      (cycle + [cycle.first]).join(" → ")
    end

    def initialize(cycles)
      @cycles = cycles
      super("Dependency cycle detected: #{cycles.map { |c| self.class.describe(c) }.join(", ")}")
    end
  end

  class ConventionError < Error
    EXIT_CODE = 5

    attr_reader :violations

    def initialize(violations)
      @violations = violations
      super("Convention violations:\n#{violations.map { |v| "  - #{v}" }.join("\n")}")
    end
  end

  class PackageNotFoundError < Error
    EXIT_CODE = 4

    def initialize(name)
      super("Package not found: #{name}")
    end
  end

  class PackageExistsError < Error
    def initialize(name)
      super("Package already exists: #{name}")
    end
  end

  class BootstrapError < Error; end

  class InvalidBaseRefError < Error
    EXIT_CODE = 6

    def initialize(ref, reason: nil)
      super(reason || "Base ref '#{ref}' does not exist. Check the branch name or pass a valid --base ref.")
    end
  end

  class GemfileParseError < Error
    def initialize(path, cause_message)
      super("Failed to parse Gemfile at #{path}: #{cause_message}")
    end
  end

  class CacheError < Error; end

  class TaskNotDefinedError < Error
    EXIT_CODE = 7

    def initialize(task)
      super("rake task '#{task}' is not defined in any package.")
    end
  end
end
