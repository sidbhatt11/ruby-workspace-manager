# frozen_string_literal: true

require "yaml"
require "json"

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
      # requires_files with include: only when the commit changed a Gemfile.
      "PostCommit" => ["RwmGraph", { "command" => %w[bundle exec rwm graph],
                                     "requires_files" => true, "include" => ["**/Gemfile"] }]
    }.freeze

    def initialize(workspace_root)
      @root = workspace_root
    end

    # Sets up overcommit: configures .overcommit.yml, installs the hooks and
    # signs them and the config.
    # Returns true if overcommit was installed successfully.
    def setup
      configure_hooks
      installed = install_hooks
      sign_config if installed
      installed
    end

    private

    def install_hooks
      system("bundle", "exec", "overcommit", "--install", chdir: @root,
             out: File::NULL, err: File::NULL)
    end

    # The config, and the hooks rwm added: Overcommit refuses to run a hook
    # whose signature it has not recorded.
    def sign_config
      [[], ["pre-push"], ["post-commit"]].each do |hook|
        system("bundle", "exec", "overcommit", "--sign", *hook, chdir: @root,
               out: File::NULL, err: File::NULL)
      end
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
      text + "# Added by rwm: runs rwm's #{type} hook script.\n#{type}:\n" + hook_lines(type, "  ").join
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
