# frozen_string_literal: true

require "simplecov"
SimpleCov.start do
  skip "/spec/"
  enable_coverage :branch
  minimum_coverage line: 90, branch: 80
end

require "rwm"
require "tmpdir"
require "fileutils"
require "open3"
require "rbconfig"

RSpec.configure do |config|
  config.expect_with :rspec do |expectations|
    expectations.include_chain_clauses_in_custom_matcher_descriptions = true
  end

  config.mock_with :rspec do |mocks|
    mocks.verify_partial_doubles = true
  end

  config.shared_context_metadata_behavior = :apply_to_host_groups
  config.order = :random

  # --verbose sets a process-wide flag; left on, it leaks [rwm debug] lines
  # into later specs that read stderr, depending on the random order.
  config.after { Rwm.verbose = false }
end

# Helper to create a temporary monorepo fixture
module FixtureHelper
  def create_fixture_workspace(dir, packages: {})
    # Initialize a git repo so Workspace.find can detect the root
    unless File.directory?(File.join(dir, ".git"))
      system("git", "init", "--quiet", "--initial-branch=main", dir)
    end
    FileUtils.mkdir_p(File.join(dir, "libs"))
    FileUtils.mkdir_p(File.join(dir, "apps"))

    packages.each do |name, opts|
      type = opts[:type] || :lib
      deps = opts[:deps] || []
      parent = type == :lib ? "libs" : "apps"
      pkg_dir = File.join(dir, parent, name.to_s)

      FileUtils.mkdir_p(File.join(pkg_dir, "lib"))

      # Build Gemfile with path dependencies
      gemfile_lines = [
        '# frozen_string_literal: true',
        '',
        'source "https://rubygems.org"',
        '',
        'gemspec',
        '',
        'gem "rake"',
        ''
      ]

      deps.each do |dep|
        dep_info = packages[dep]
        dep_type = dep_info ? (dep_info[:type] || :lib) : :lib
        dep_parent = dep_type == :lib ? "libs" : "apps"
        rel_path = "../../#{dep_parent}/#{dep}"
        gemfile_lines << "gem \"#{dep}\", path: \"#{rel_path}\""
      end

      File.write(File.join(pkg_dir, "Gemfile"), gemfile_lines.join("\n") + "\n")

      # Minimal gemspec
      File.write(File.join(pkg_dir, "#{name}.gemspec"), <<~GEMSPEC)
        Gem::Specification.new do |spec|
          spec.name = "#{name}"
          spec.version = "0.1.0"
          spec.authors = ["Test"]
          spec.summary = "Test gem"
          spec.files = Dir.glob("lib/**/*")
          spec.require_paths = ["lib"]
        end
      GEMSPEC

      # Rakefile
      if opts[:rakefile] != false
        rakefile_content = opts[:rakefile_content] || <<~RAKEFILE
          task :spec do; end
          task :bootstrap do; end
          task default: :spec
        RAKEFILE
        File.write(File.join(pkg_dir, "Rakefile"), rakefile_content)
      end

      # lib entry
      mod_name = name.to_s.split("_").map(&:capitalize).join
      File.write(File.join(pkg_dir, "lib", "#{name}.rb"), <<~RUBY)
        module #{mod_name}; end
      RUBY
    end

    dir
  end
end

# LC_ALL=C makes Ruby tag subprocess output as US-ASCII. Setting the default
# external encoding reproduces that inside the test process.
module LocaleHelper
  def with_c_locale_encoding
    original = Encoding.default_external
    set_default_external(Encoding::US_ASCII)
    yield
  ensure
    set_default_external(original)
  end

  private

  def set_default_external(encoding)
    verbose, $VERBOSE = $VERBOSE, nil
    Encoding.default_external = encoding
  ensure
    $VERBOSE = verbose
  end
end

# Runs bin/rwm as a separate process, loading lib/ from this checkout. Without
# -I, a fixture directory has no bundle to find rwm through and bin/rwm dies
# with a LoadError, which an exit-status check would mistake for a result.
module BinHelper
  BIN = File.expand_path("../bin/rwm", __dir__)
  LIB = File.expand_path("../lib", __dir__)

  # Runs outside the spec run's own bundle: a half-cleared bundle environment
  # (GEM_HOME, BUNDLER_VERSION left behind) can load two copies of Bundler.
  def run_bin_rwm(*args, dir: Dir.pwd)
    Bundler.with_unbundled_env do
      Open3.capture3(RbConfig.ruby, "-I", LIB, BIN, *args, chdir: dir)
    end
  end
end

RSpec.configure do |config|
  config.include FixtureHelper
  config.include BinHelper
  config.include LocaleHelper
end
