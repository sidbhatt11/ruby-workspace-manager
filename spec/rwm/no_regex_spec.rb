# frozen_string_literal: true

require "spec_helper"
require "ripper"

# Plain string operations are easier to review than regular expressions, and
# cannot be slowed down by crafted input (CodeQL rb/polynomial-redos).
RSpec.describe "Regular expressions" do
  root = File.expand_path("../..", __dir__)
  lib_files = Dir[File.join(root, "lib", "**", "*.rb")].sort

  it "are not written as literals in lib/" do
    offenders = lib_files.flat_map do |file|
      Ripper.lex(File.read(file))
            .select { |(_, event, _)| event == :on_regexp_beg }
            .map { |((line, _), _, _)| "#{file.delete_prefix("#{root}/")}:#{line}" }
    end

    expect(offenders).to be_empty
  end

  it "are not built at runtime in lib/" do
    offenders = lib_files.select { |file| File.read(file).include?("Regexp.") }
                         .map { |file| file.delete_prefix("#{root}/") }

    expect(offenders).to be_empty
  end

  it "are not used in the shell completions" do
    offenders = %w[rwm.bash rwm.zsh].select { |name| File.read(File.join(root, "completions", name)).include?("=~") }

    expect(offenders).to be_empty
  end
end
