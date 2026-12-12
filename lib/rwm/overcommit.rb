# frozen_string_literal: true

require "yaml"
require "fileutils"

module Rwm
  class Overcommit
    HOOK_TYPES = %w[PrePush PostCommit].freeze

    PRE_PUSH_SCRIPT = <<~BASH
      #!/bin/bash
      bundle exec rwm check
    BASH

    POST_COMMIT_SCRIPT = <<~BASH
      #!/bin/bash
      # Only rebuild graph if a Gemfile changed in this commit
      if git diff-tree --no-commit-id --name-only -r HEAD 2>/dev/null | grep -q 'Gemfile'; then
        bundle exec rwm graph
      fi
    BASH

    def initialize(workspace_root)
      @root = workspace_root
    end

    # Sets up overcommit: installs hooks, configures .overcommit.yml,
    # creates hook scripts, and signs the config.
    # Returns true if overcommit was installed successfully.
    def setup
      configure_hooks
      create_hook_scripts
      installed = install_hooks
      sign_config if installed
      installed
    end

    private

    def install_hooks
      system("bundle", "exec", "overcommit", "--install", chdir: @root,
             out: File::NULL, err: File::NULL)
    end

    def sign_config
      system("bundle", "exec", "overcommit", "--sign", chdir: @root,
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

      HOOK_TYPES.each do |type|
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

    # The text with rwm's CustomScript hook enabled for type; the same text when
    # it already is; nil when it can only be added by rewriting the file.
    def with_hook(text, type)
      config = YAML.safe_load(text) || {}
      return nil unless config.is_a?(Hash)

      section = config[type]
      return text if hook_enabled?(section)
      return append_section(text, type) unless config.key?(type)
      return nil unless section.nil? || (section.is_a?(Hash) && !section.key?("CustomScript"))

      insert_under_header(text, type)
    rescue Psych::Exception
      nil
    end

    def append_section(text, type)
      text += "\n" unless text.empty? || text.end_with?("\n")
      text += "\n" unless text.empty?
      text + "# Added by rwm: runs rwm's #{type} hook script.\n#{type}:\n  CustomScript:\n    enabled: true\n"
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
      lines.insert(header + 1, "#{indent}CustomScript:\n", "#{indent * 2}enabled: true\n")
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
      config.is_a?(Hash) && types.all? { |type| hook_enabled?(config[type]) }
    rescue Psych::Exception
      false
    end

    # YAML values can be anything, so check each level is a mapping before reading it.
    def hook_enabled?(section)
      section.is_a?(Hash) && section["CustomScript"].is_a?(Hash) && section["CustomScript"]["enabled"] == true
    end

    def warn_add_by_hand(type)
      $stderr.puts "Warning: could not add rwm's #{type} hook to .overcommit.yml without rewriting the file; " \
                   "left it unchanged. To enable it, add:\n  #{type}:\n    CustomScript:\n      enabled: true"
    end

    def create_hook_scripts
      create_script("pre_push", "rwm_check", PRE_PUSH_SCRIPT)
      create_script("post_commit", "rwm_graph", POST_COMMIT_SCRIPT)
    end

    def create_script(hook_dir, name, content)
      dir = File.join(@root, ".git-hooks", hook_dir)
      FileUtils.mkdir_p(dir)
      path = File.join(dir, name)
      File.write(path, content)
      File.chmod(0o755, path)
    end
  end
end
