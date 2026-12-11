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

    def generate(packages)
      existing = load_existing
      folders = build_folders(packages)

      # rwm owns "folders" and nothing else; every other key is the user's.
      data = { "folders" => folders }.merge(existing.except("folders"))
      data["settings"] ||= {}

      File.write(file_path, JSON.pretty_generate(data) + "\n")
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

      JSON.parse(File.read(file_path))
    rescue JSON::ParserError
      {}
    end
  end
end
