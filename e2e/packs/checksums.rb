# frozen_string_literal: true

require "digest"

# Checks the .gem files in vendor/cache against the CHECKSUMS section of
# Gemfile.lock. A swapped binary shows in a diff only as "Binary file not
# shown"; with this check it also needs a visible change to the lockfile,
# which can be compared with https://rubygems.org/info/<name>.
module E2EPacks
  CACHE = File.join(__dir__, "vendor", "cache")
  LOCKFILE = File.join(__dir__, "Gemfile.lock")

  # The lockfile's checksums by .gem file name, e.g.
  # "prism (2.3.0-x86_64-darwin) sha256=..." gives "prism-2.3.0-x86_64-darwin.gem".
  def self.expected
    section = File.read(LOCKFILE).split("\n\n").find { |block| block.start_with?("CHECKSUMS\n") }
    raise "#{LOCKFILE} has no CHECKSUMS section" unless section

    section.lines.drop(1).to_h do |line|
      gem, checksum = line.strip.split(" sha256=")
      name, version = gem.delete_suffix(")").split(" (")
      ["#{name}-#{version}.gem", checksum.to_s]
    end
  end

  # What is wrong, one message per file; empty when every file matches.
  def self.problems
    expected = self.expected
    actual = Dir.children(CACHE).select { |file| file.end_with?(".gem") }
                .to_h { |file| [file, Digest::SHA256.file(File.join(CACHE, file)).hexdigest] }

    (expected.keys | actual.keys).sort.filter_map do |file|
      if !actual.key?(file)
        "#{file}: in Gemfile.lock but not in vendor/cache"
      elsif !expected.key?(file)
        "#{file}: in vendor/cache but not in Gemfile.lock"
      elsif expected[file].empty?
        "#{file}: Gemfile.lock has no checksum for it"
      elsif expected[file] != actual[file]
        "#{file}: sha256 #{actual[file]} does not match Gemfile.lock's #{expected[file]}"
      end
    end
  end

  def self.verify!
    found = problems
    raise "e2e/packs failed its checksum check:\n#{found.join("\n")}" unless found.empty?
  end
end
