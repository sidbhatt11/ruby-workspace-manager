# frozen_string_literal: true

require "yaml"
require "json"
require "open3"

module Rwm
  class Overcommit
    # Overcommit runs a hook it does not know only if its config names a
    # command; each gets its own name, so a CustomScript of the user's is
    # left alone. (Before #58 rwm wrote CustomScript with no command, which
    # Overcommit skipped without a word.) The commands run rwm directly: a
    # hook pointing at a script in the repository is signed with the script's
    # contents once the script is committed, so committing it would make
    # Overcommit refuse the hook until someone signed it again.
    HOOKS = {
      "PrePush" => ["RwmCheck", { "command" => %w[bundle exec rwm check] }],
      # Only when the commit touched a Gemfile, deletions included: Overcommit's
    # own file list (requires_files/include) leaves deleted files out. --root
    # and -m --first-parent cover a first commit and a merge commit.
      "PostCommit" => ["RwmGraph", { "command" => ["sh", "-c", <<~SH.chomp] }]
        if git diff-tree --root -m --first-parent --no-commit-id --name-only -r HEAD | grep -q Gemfile; then exec bundle exec rwm graph; fi
      SH
    }.freeze

    # Overcommit runs no hook until its config, and each hook rwm adds, has
    # been signed. rwm never signs: signing approves every unsigned change of
    # that kind, a teammate's too, so the user runs these after reviewing what
    # each one lists.
    SIGN_COMMANDS = [
      "bundle exec overcommit --sign",
      "bundle exec overcommit --sign pre-push",
      "bundle exec overcommit --sign post-commit"
    ].freeze

    # Whether the last #setup changed .overcommit.yml, so it needs signing.
    attr_reader :changed_config

    def initialize(workspace_root)
      @root = workspace_root
      @replaced_hooks = []
    end

    # The git hooks rwm needs that something other than Overcommit replaced,
    # after the last #setup.
    attr_reader :replaced_hooks

    # Installs Overcommit's git hooks if they are not installed yet, then adds
    # rwm's hooks to .overcommit.yml; signing is left to the user
    # (SIGN_COMMANDS). overcommit --install approves the configuration as it
    # stands, so it runs only on a first install, and before rwm edits the
    # file: it never approves rwm's change, or a teammate's on a later
    # bootstrap. Hooks something else replaced are reported, not reinstalled,
    # since reinstalling would approve the configuration again. Returns true
    # if Overcommit's hooks are in place.
    def setup
      @changed_config = false
      @replaced_hooks = []
      script, hooks = overcommit_hooks
      installed = if script.nil?
                    install_hooks
                  else
                    @replaced_hooks = hooks.reject { |hook| File.file?(hook) && File.read(hook) == File.read(script) }
                                           .map { |hook| File.basename(hook) }
                    @replaced_hooks.empty?
                  end
      configure_hooks
      installed
    end

    private

    # overcommit --install copies its overcommit-hook script to each git hook.
    # The script's path, nil when Overcommit is not installed, and the paths
    # of the hooks rwm needs.
    def overcommit_hooks
      path, _, status = Open3.capture3("git", "-C", @root, "rev-parse", "--git-path", "hooks")
      return [nil, []] unless status.success?

      dir = File.expand_path(Rwm.utf8(path).chomp, @root)
      script = File.join(dir, "overcommit-hook")
      [File.file?(script) ? script : nil, %w[pre-push post-commit].map { |hook| File.join(dir, hook) }]
    end

    def install_hooks
      system("bundle", "exec", "overcommit", "--install", chdir: @root,
             out: File::NULL, err: File::NULL)
    end

    # Edits .overcommit.yml as text, so the user's comments and layout survive.
    # A hook that cannot be added by inserting lines is left for the user, with
    # a warning saying what to add; the file is never rewritten wholesale.
    def configure_hooks
      config_path = File.join(@root, ".overcommit.yml")
      original = File.exist?(config_path) ? File.read(config_path) : ""
      text = original
      added = []

      HOOKS.each_key do |type|
        updated = with_hook(text, type)
        if updated.nil?
          warn_add_by_hand(type)
        elsif updated != text
          text = updated
          added << type
        end
      end

      return if added.empty?

      unless hooks_enabled?(text, added)
        added.each { |type| warn_add_by_hand(type) }
        return
      end

      File.write(config_path, text)
      @changed_config = true
    end

    # The text with rwm's hook enabled for type; the same text when
    # it already is; nil when it can only be added by rewriting the file.
    def with_hook(text, type)
      config = YAML.safe_load(text) || {}
      return nil unless config.is_a?(Hash)

      section = config[type]
      name, = HOOKS[type]
      return text if hook_enabled?(section, name)
      return append_section(text, type) unless config.key?(type)
      return nil unless section.nil? || (section.is_a?(Hash) && !section.key?(name))

      insert_under_header(text, type)
    rescue Psych::Exception
      nil
    end

    def append_section(text, type)
      text += "\n" unless text.empty? || text.end_with?("\n")
      text += "\n" unless text.empty?
      text + "# Added by rwm: its #{HOOKS[type].first} hook.\n#{type}:\n" + hook_lines(type, "  ").join
    end

    # Inserts the hook right under an existing block-style "Type:" line, at the
    # indentation the file already uses.
    def insert_under_header(text, type)
      lines = text.lines
      headers = lines.each_index.select { |i| section_header?(lines[i], type) }
      return nil unless headers.size == 1

      header = headers.first
      child = lines[(header + 1)..].find { |line| child_line?(line) }
      indent = child ? child[0, child.length - child.lstrip.length] : "  "
      lines[header] += "\n" unless lines[header].end_with?("\n")
      lines.insert(header + 1, *hook_lines(type, indent))
      lines.join
    end

    # "Type:" alone on its line, optionally followed by a comment.
    def section_header?(line, type)
      rest = line.chomp
      return false unless rest.start_with?("#{type}:")

      rest = rest.delete_prefix("#{type}:").strip
      rest.empty? || rest.start_with?("#")
    end

    # An indented line with content that is not a comment.
    def child_line?(line)
      content = line.strip
      line.start_with?(" ", "\t") && !content.empty? && !content.start_with?("#")
    end

    def hooks_enabled?(text, types)
      config = YAML.safe_load(text)
      config.is_a?(Hash) && types.all? { |type| hook_enabled?(config[type], HOOKS[type].first) }
    rescue Psych::Exception
      false
    end

    # YAML values can be anything, so check each level is a mapping before reading it.
    def hook_enabled?(section, name)
      section.is_a?(Hash) && section[name].is_a?(Hash) && section[name]["enabled"] == true
    end

    # Values written as JSON, which is YAML too: "**/Gemfile" unquoted would
    # read as an alias.
    def hook_lines(type, indent)
      name, settings = HOOKS[type]
      ["#{indent}#{name}:\n", "#{indent * 2}enabled: true\n"] +
        settings.map { |key, value| "#{indent * 2}#{key}: #{JSON.generate(value)}\n" }
    end

    def warn_add_by_hand(type)
      $stderr.puts "Warning: could not add rwm's #{type} hook to .overcommit.yml without rewriting the file; " \
                   "left it unchanged. To enable it, add:\n  #{type}:\n#{hook_lines(type, "  ").map { |line| "  #{line}" }.join.chomp}"
    end
  end
end
