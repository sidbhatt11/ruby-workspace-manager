# frozen_string_literal: true

# Bundler DSL extension for rwm workspaces.
#
# Usage in a package Gemfile:
#
#   require "rwm/gemfile"
#
#   source "https://rubygems.org"
#   gemspec
#
#   rwm_lib "auth"

require "bundler"
require "open3"
require "set"

module Rwm
  @resolved_libs = Set.new
  @workspace_root = nil

  def self.resolved_libs
    @resolved_libs
  end

  def self.workspace_root
    @workspace_root
  end

  def self.workspace_root=(path)
    @workspace_root = path
  end

  def self.lib_path(name)
    raise "rwm: workspace root not set (was rwm_lib used in the Gemfile?)" unless @workspace_root

    File.join(@workspace_root, "libs", name.to_s, "lib")
  end

  module GemfileDsl
    # The repository of the Gemfile that called rwm_lib, not of the current
    # directory: Bundler may be run from anywhere with BUNDLE_GEMFILE.
    def rwm_workspace_root
      @rwm_workspace_root ||= begin
        dir = @rwm_gemfile_dir || Dir.pwd
        out, _, status = Open3.capture3("git", "-C", dir, "rev-parse", "--show-toplevel")
        root = status.success? ? out.dup.force_encoding(Encoding::UTF_8).strip : ""
        raise "rwm: not inside a git repository" if root.empty?
        Rwm.workspace_root ||= root
        root
      end
    end

    def rwm_lib(name, **opts)
      @rwm_gemfile_dir ||= caller_dir(caller_locations(1, 1).first)
      name = name.to_s
      @rwm_resolved ||= Set.new
      return if @rwm_resolved.include?(name)

      path = File.join(rwm_workspace_root, "libs", name)

      unless File.directory?(path)
        raise "rwm_lib '#{name}': no library found at libs/#{name}. " \
              "Libraries must live in libs/. Create one with: rwm new lib #{name}"
      end

      @rwm_resolved.add(name)
      Rwm.resolved_libs.add(name) unless @rwm_scanning

      gem(name, **opts, path: path)

      # Resolve transitive workspace deps from the target lib's Gemfile
      target_gemfile = File.join(path, "Gemfile")
      return unless File.exist?(target_gemfile)

      scan_transitive_deps(target_gemfile).each { |dep_name| rwm_lib(dep_name) }
    end

    private

    # Bundler evaluates a Gemfile under its own path, so the caller's location
    # names the Gemfile (or a file it pulled in with eval_gemfile).
    def caller_dir(location)
      path = location&.path
      return unless path && File.file?(path)

      File.dirname(File.expand_path(path))
    end

    def scan_transitive_deps(gemfile_path)
      sandbox = Bundler::Dsl.new
      sandbox.instance_variable_set(:@rwm_scanning, true)
      sandbox.eval_gemfile(gemfile_path)

      libs_prefix = File.join(rwm_workspace_root, "libs") + "/"
      gemfile_dir = File.dirname(gemfile_path)

      sandbox.dependencies.each_with_object([]) do |dep, result|
        source = dep.source
        next unless source.is_a?(Bundler::Source::Path)

        dep_path = File.expand_path(source.path.to_s, gemfile_dir)
        next unless dep_path.start_with?(libs_prefix)

        result << File.basename(dep_path)
      end
    end

  end
end

Bundler::Dsl.prepend(Rwm::GemfileDsl)
