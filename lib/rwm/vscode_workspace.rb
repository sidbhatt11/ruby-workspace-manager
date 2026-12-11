# frozen_string_literal: true

require "json"

module Rwm
  class VscodeWorkspace
    attr_reader :root

    def initialize(root)
      @root = root
    end

    def file_path
      File.join(root, "#{File.basename(root)}.code-workspace")
    end

    # Returns false and leaves the file alone when an existing file cannot be
    # read as a JSON object: rewriting it would throw the user's content away.
    def generate(packages)
      existing = load_existing
      unless existing
        $stderr.puts "Warning: #{File.basename(file_path)} is not valid JSON with an object at the top level; left unchanged."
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

    def load_existing
      return {} unless File.exist?(file_path)

      data = JSON.parse(File.read(file_path))
      data.is_a?(Hash) ? data : nil
    rescue JSON::ParserError
      nil
    end
  end
end
