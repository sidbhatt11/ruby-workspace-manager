# frozen_string_literal: true

require "spec_helper"

# The exit codes are a compatibility promise (docs/command-reference.md). This
# keeps the table in step with the error classes, and keeps the docs from
# naming a code that does not exist. It cannot tell a wrong but existing code
# (the docs said 1 for an undefined task and a convention violation, long
# after those became 7 and 5); the e2e suite checks what each command exits.
RSpec.describe "Exit codes in the docs" do
  root = File.expand_path("../..", __dir__)
  doc_files = [File.join(root, "README.md")] + Dir[File.join(root, "docs", "*.md")]

  def table_codes(text)
    section = text.split("## Exit codes", 2).last.split("\n## ", 2).first
    section.lines.filter_map do |line|
      cells = line.split("|").map(&:strip)
      code = cells[1].to_s.delete("`")
      Integer(code) if !code.empty? && code.each_char.all? { |char| ("0".."9").cover?(char) }
    end
  end

  it "lists exactly the codes rwm exits with" do
    table = table_codes(File.read(File.join(root, "docs", "command-reference.md")))
    errors = ObjectSpace.each_object(Class).select { |klass| klass <= Rwm::Error }
    used = ([0, 1, 130] + errors.map { |klass| klass::EXIT_CODE }).uniq.sort

    expect(table.sort).to eq(used)
  end

  it "names only those codes wherever it says a command exits with one" do
    table = table_codes(File.read(File.join(root, "docs", "command-reference.md")))
    stray = doc_files.flat_map do |file|
      words = File.read(file).split.map { |word| word.delete("`*.,;:()") }
      words.each_cons(2).filter_map do |verb, code|
        next unless %w[exit exits Exit Exits].include?(verb) && !code.empty? && code.each_char.all? { |c| ("0".."9").cover?(c) }

        "#{File.basename(file)}: exits #{code}" unless table.include?(Integer(code))
      end
    end

    expect(stray).to be_empty
  end
end
