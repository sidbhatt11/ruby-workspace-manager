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
require "pathname"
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
    # The repository of the top-level Gemfile being evaluated, not of the
    # current directory: Bundler may be run from anywhere with BUNDLE_GEMFILE.
    # @gemfiles is Bundler::Dsl's own list of evaluated Gemfiles, top-level
    # first, as expanded paths (the same from Bundler 2.4 to 4.0); a helper
    # file or a Gemfile pulled in with eval_gemfile does not decide the root.
    def rwm_workspace_root
      @rwm_workspace_root ||= begin
        top_gemfile = Array(@gemfiles).first
        dir = top_gemfile ? File.dirname(top_gemfile.to_s) : Dir.pwd
        out, _, status = Open3.capture3("git", "-C", dir, "rev-parse", "--show-toplevel")
        root = status.success? ? out.dup.force_encoding(Encoding::UTF_8).strip : ""
        raise "rwm: not inside a git repository" if root.empty?
        Rwm.workspace_root ||= root
        root
      end
    end

    def rwm_lib(name, **opts)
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

      gem(name, **opts, path: relative_to_gemfile(path))

      # Resolve transitive workspace deps from the target lib's Gemfile
      target_gemfile = File.join(path, "Gemfile")
      return unless File.exist?(target_gemfile)

      scan_transitive_deps(target_gemfile).each { |dep_name| rwm_lib(dep_name) }
    end

    private

    # Bundler resolves a relative path: against the directory of the Gemfile
    # being evaluated (gemfile_root) and writes it into the lockfile as given,
    # so a relative path reads the same in every checkout; an absolute one
    # breaks a committed lockfile everywhere else. git reports the root with
    # symlinks resolved, so the Gemfile's directory is resolved too.
    #
    # Bundler expands that path textually from the unresolved directory, so it
    # is kept only if it lands on the library from there too; a Gemfile reached
    # through a symlink at another depth gets the absolute path instead.
    def relative_to_gemfile(path)
      base = gemfile_root.to_s
      real_base = File.directory?(base) ? File.realpath(base) : base
      relative = Pathname.new(path).relative_path_from(Pathname.new(real_base)).to_s
      landed = File.expand_path(relative, base)
      File.exist?(landed) && File.realpath(landed) == File.realpath(path) ? relative : path
    end

    def scan_transitive_deps(gemfile_path)
      sandbox = Bundler::Dsl.new
      sandbox.instance_variable_set(:@rwm_scanning, true)
      sandbox.eval_gemfile(gemfile_path)

      libs_prefix = File.join(rwm_workspace_root, "libs") + "/"

      sandbox.dependencies.each_with_object([]) do |dep, result|
        source = dep.source
        next unless source.is_a?(Bundler::Source::Path)

        dep_path = File.expand_path(source.path.to_s, source.root_path.to_s)
        next unless dep_path.start_with?(libs_prefix)

        result << File.basename(dep_path)
      end
    end

  end
end

Bundler::Dsl.prepend(Rwm::GemfileDsl)
