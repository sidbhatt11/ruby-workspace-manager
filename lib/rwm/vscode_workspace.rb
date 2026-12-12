# frozen_string_literal: true

require "json"

module Rwm
  class VscodeWorkspace
    NOT_A_JSON_OBJECT = "is not valid JSON with an object at the top level"
    HAS_COMMENTS = "has comments, which rewriting it would drop"
    JSON_WHITESPACE = [" ", "\t", "\n", "\r"].freeze

    attr_reader :root

    def initialize(root)
      @root = root
    end

    def file_path
      File.join(root, "#{File.basename(root)}.code-workspace")
    end

    # Returns false and leaves the file alone when rewriting it would lose
    # something: content that is not a JSON object, or comments.
    def generate(packages)
      existing, problem = load_existing
      if problem
        $stderr.puts "Warning: #{File.basename(file_path)} #{problem}; left unchanged."
        return false
      end

      folders = build_folders(packages)

      # rwm owns "folders" and nothing else; every other key is the user's.
      data = { "folders" => folders }.merge(existing.except("folders"))
      data["settings"] ||= {}

      File.write(file_path, JSON.pretty_generate(data) + "\n")
      true
    end

    private

    def build_folders(packages)
      folders = [{ "path" => "." }]

      libs = packages.select(&:lib?).sort_by(&:name)
      apps = packages.select(&:app?).sort_by(&:name)

      (libs + apps).each do |pkg|
        folders << { "path" => pkg.relative_path(root) }
      end

      folders
    end

    # Returns [contents, nil], or [nil, why the file must not be rewritten].
    def load_existing
      return [{}, nil] unless File.exist?(file_path)

      text = File.read(file_path, encoding: Encoding::UTF_8)
      return [nil, NOT_A_JSON_OBJECT] unless text.valid_encoding?

      return [{}, nil] if text.strip.empty?

      json, has_comments = strip_trailing_commas(text)
      return [nil, HAS_COMMENTS] if has_comments

      data = JSON.parse(json)
      data.is_a?(Hash) ? [data, nil] : [nil, NOT_A_JSON_OBJECT]
    rescue JSON::ParserError, ArgumentError
      [nil, NOT_A_JSON_OBJECT]
    end

    # VS Code accepts trailing commas and comments in this file, and how the
    # json gem treats them depends on its version. Scanning outside strings,
    # drop commas that close an object or array, and report any comment.
    def strip_trailing_commas(text)
      chars = text.chars
      out = +""
      in_string = escaped = has_comments = false

      chars.each_with_index do |char, i|
        if in_string
          if escaped
            escaped = false
          elsif char == "\\"
            escaped = true
          elsif char == '"'
            in_string = false
          end
        elsif char == '"'
          in_string = true
        elsif char == "/" && ["/", "*"].include?(chars[i + 1])
          has_comments = true
        elsif char == ","
          following = i + 1
          following += 1 while JSON_WHITESPACE.include?(chars[following])
          next if chars[following] == "}" || chars[following] == "]"
        end
        out << char
      end

      [out, has_comments]
    end
  end
end
