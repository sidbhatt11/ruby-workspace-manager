# frozen_string_literal: true

require "digest"

# Checks the .gem files in vendor/cache against the CHECKSUMS section of
# Gemfile.lock. A swapped binary shows in a diff only as "Binary file not
# shown"; with this check it also needs a visible change to the lockfile,
# which can be compared with https://rubygems.org/info/<name>.
#
# Whatever uses the packs takes them from verify!, which returns the bytes it
# checked: there is no second listing of the directory that could see a file
# the check did not (a ".GEM" name, say, on a case-insensitive file system).
module E2EPacks
  CACHE = File.join(__dir__, "vendor", "cache")
  LOCKFILE = File.join(__dir__, "Gemfile.lock")

  # The lockfile's checksums by .gem file name, e.g.
  # "prism (2.3.0-x86_64-darwin) sha256=..." gives "prism-2.3.0-x86_64-darwin.gem",
  # and the problems found reading them.
  def self.expected(lockfile)
    section = File.read(lockfile).split("\n\n").find { |block| block.start_with?("CHECKSUMS\n") }
    return [{}, ["#{lockfile} has no CHECKSUMS section"]] unless section

    checksums = {}
    problems = []
    section.lines.drop(1).each do |line|
      gem, checksum = line.strip.split(" sha256=")
      name, version = gem.delete_suffix(")").split(" (")
      file = "#{name}-#{version}.gem"
      problems << "#{file}: listed more than once in CHECKSUMS" if checksums.key?(file)
      problems << "#{file}: not a plain file name" if file.include?("/")
      checksums[file] = checksum.to_s
    end
    [checksums, problems]
  end

  # The packs' bytes by file name, each matching the lockfile, and what is
  # wrong: one message per entry in the directory or the lockfile.
  def self.check(cache: CACHE, lockfile: LOCKFILE)
    checksums, problems = expected(lockfile)
    verified = {}
    (checksums.keys | Dir.children(cache)).sort.each do |file|
      path = File.join(cache, file)
      if !checksums.key?(file)
        problems << "#{file}: in vendor/cache but not in Gemfile.lock"
      elsif !File.exist?(path)
        problems << "#{file}: in Gemfile.lock but not in vendor/cache"
      elsif checksums[file].empty?
        problems << "#{file}: Gemfile.lock has no checksum for it"
      elsif !File.file?(path)
        problems << "#{file}: not a regular file"
      else
        data = File.binread(path)
        actual = Digest::SHA256.hexdigest(data)
        if actual == checksums[file]
          verified[file] = data
        else
          problems << "#{file}: sha256 #{actual} does not match Gemfile.lock's #{checksums[file]}"
        end
      end
    end
    [verified, problems]
  end

  def self.problems(**dirs) = check(**dirs).last

  def self.verify!(**dirs)
    verified, problems = check(**dirs)
    raise "e2e/packs failed its checksum check:\n#{problems.join("\n")}" unless problems.empty?

    verified
  end
end
