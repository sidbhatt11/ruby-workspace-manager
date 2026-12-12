# frozen_string_literal: true

# The rescue for OptionParser::ParseError is evaluated for every error, so the
# constant must exist even when the command that ran never loaded optparse.
require "optparse"
require "delegate"

module Rwm
  class CLI
    # Writes through to a stream until a write fails, then drops output, so a
    # failed write never stops the command partway. The reader going away
    # (EPIPE, as after `rwm run spec | head`) or the terminal closing (EIO) is
    # expected; CLI.run reports any other failure of stdout.
    class OutputGuard < SimpleDelegator
      READER_GONE = [Errno::EPIPE, Errno::EIO].freeze

      %i[write print puts printf putc flush].each do |name|
        define_method(name) do |*args|
          return if @failure

          __getobj__.public_send(name, *args)
        rescue SystemCallError, IOError => e
          @failure = e
          nil
        end
      end

      def unexpected_failure
        @failure unless READER_GONE.any? { |error| @failure.is_a?(error) }
      end

      def <<(obj)
        write(obj)
        self
      end
    end

    COMMANDS = {
      "init"      => "Commands::Init",
      "bootstrap" => "Commands::Bootstrap",
      "new"       => "Commands::New",
      "info"      => "Commands::Info",
      "graph"     => "Commands::Graph",
      "check"     => "Commands::Check",
      "list"      => "Commands::List",
      "run"       => "Commands::Run",
      "affected"  => "Commands::Affected",
      "cache"     => "Commands::Cache"
    }.freeze

    def self.run(argv)
      out = $stdout
      err = $stderr
      # Unbuffered, so task output reaches a pipe (a CI log) as it arrives, and
      # a failed write leaves nothing behind for the flush Process.spawn does
      # before it forks, which would fail every task started afterwards.
      out.sync = true
      $stdout = stdout_guard = OutputGuard.new(out)
      $stderr = stderr_guard = OutputGuard.new(err)
      Subprocess.reset
      previous_traps = {}
      trap_stop_signals(previous_traps)
      code = new(argv).run
      error = stdout_guard.unexpected_failure
      return code unless error

      # stdout carries the command's data, so losing part of it is a failure;
      # stderr is diagnostics only, and nothing about it goes to stdout.
      # Errno messages carry the call site ("... @ rb_sys_fail_on_write - <STDOUT>").
      reason = error.is_a?(SystemCallError) ? SystemCallError.new(nil, error.errno).message : error.message
      stderr_guard.puts "rwm: writing to stdout failed (#{reason}); later output was dropped"
      code.zero? ? 1 : code
    rescue Interrupt
      # A signal after the command finished but before the traps are restored.
      130
    ensure
      # A signal now no longer raises: the command has its exit code. The traps
      # are restored last, as a restored default handler may raise again; what
      # escapes from here bin/rwm turns into 130.
      Subprocess.stop
      $stdout = out if out
      $stderr = err if err
      previous_traps&.each { |signal, handler| Signal.trap(signal, handler || "DEFAULT") }
      Subprocess.reset
    end

    # Signals that stop the command. The first raises Interrupt, which exits
    # 130 and sends SIGTERM to the children rwm started outside a task run
    # (Subprocess); a task run
    # installs its own handling for the length of the run. A signal that was
    # ignored when rwm started (nohup) stays ignored.
    STOP_SIGNALS = %w[INT TERM HUP QUIT].freeze

    # Records each handler it replaces in previous as it goes, so a signal
    # during installation leaves nothing unrestored.
    def self.trap_stop_signals(previous)
      # Raises once: a second signal while rwm is stopping is ignored, so the
      # stop runs to its end.
      handler = proc { raise Interrupt if Subprocess.stop && Subprocess.interrupt_now? }
      STOP_SIGNALS.each do |signal|
        previous[signal] = Signal.trap(signal, handler)
        Signal.trap(signal, "IGNORE") if previous[signal] == "IGNORE"
      end
    end
    private_class_method :trap_stop_signals

    def initialize(argv)
      @argv = argv.dup
    end

    def run
      parse_global_flags

      command_name = @argv.shift

      if command_name.nil? || %w[-h --help help].include?(command_name)
        print_help
        return 0
      end

      if %w[-v --version version].include?(command_name)
        puts "rwm #{Rwm::VERSION}"
        return 0
      end

      check_required_tools

      # Unknown commands are treated as task names: `rwm test` → `rwm run test`
      unless COMMANDS.key?(command_name)
        @argv.unshift(command_name)
        command_name = "run"
      end

      # Autoload the command
      require "rwm/commands/#{command_name}"
      const_name = COMMANDS[command_name]
      command_class = const_name.split("::").reduce(Rwm) { |mod, name| mod.const_get(name) }
      command_class.new(@argv).run
    rescue Interrupt
      $stderr.puts "\nInterrupted."
      130
    rescue Rwm::Error => e
      $stderr.puts "Error: #{e.message}"
      e.class::EXIT_CODE
    rescue OptionParser::ParseError => e
      $stderr.puts "Error: #{e.message}"
      UsageError::EXIT_CODE
    rescue StandardError => e
      $stderr.puts "Error: #{e.message}"
      Rwm.debug("#{e.class}: #{e.message}\n#{e.backtrace&.join("\n")}")
      1
    end

    private

    def parse_global_flags
      Rwm.verbose = true if ENV["RWM_DEBUG"] == "1"
      if @argv.delete("--verbose")
        Rwm.verbose = true
      end
    end

    def check_required_tools
      %w[git bundle].each do |tool|
        unless system("which", tool, out: File::NULL, err: File::NULL)
          raise Rwm::Error, "#{tool} is not installed or not in PATH."
        end
      end
    end

    def print_help
      puts <<~HELP
        rwm #{Rwm::VERSION} — Ruby Workspace Manager

        Usage: rwm <command> [options]

        Commands:
          init [--vscode]   Initialize a new rwm workspace
          bootstrap [pkg...] Install deps and run bootstrap (all if none given)
          new <type> <name> Scaffold a new app or lib
          info <name>       Show details about a package
          graph             Build and save the dependency graph
            --dot           Output in Graphviz DOT format
            --mermaid       Output in Mermaid format
          check             Validate dependency graph and conventions
          run <task> [pkg...]  Run a rake task across packages (all if none given)
          affected          Show packages affected by current changes
            --base REF      Compare against REF instead of auto-detected base
            --committed     Only consider committed changes
          list              List all packages in the workspace
          cache clean [pkg] Clear cached task results
          help              Show this help
          version           Show version

        Any unrecognized command is treated as a task name:
          rwm test              → rwm run test
          rwm test auth billing → rwm run test auth billing

        Run options (for `rwm run` and task shortcuts):
          --affected        Only run on affected packages
          --committed       Only consider committed changes (with --affected)
          --base REF        Compare against REF instead of auto-detected base
          --dry-run         Show what would run without executing
          --no-cache        Bypass task-level caching
          --buffered        Buffer output per-package
          --concurrency N   Max parallel workers (default: CPU count)

        Global options:
          -h, --help        Show this help
          -v, --version     Show version
          --verbose         Enable debug logging (or set RWM_DEBUG=1)
      HELP
    end
  end
end
