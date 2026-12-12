# frozen_string_literal: true

require "spec_helper"

# rwm/gemfile, rwm/rake and rwm/rails are required on their own, from a
# Gemfile, a Rakefile or an application, in processes that never load the
# rest of rwm. This spec process has all of rwm loaded, so each is checked in
# a fresh Ruby that requires only that file (#60).
RSpec.describe "files required on their own" do
  def run_alone(script)
    out, err, status = Open3.capture3(RbConfig.ruby, "-I", BinHelper::LIB, "-e", script)
    expect(status.success?).to be(true), "#{script}\n#{out}#{err}"
    out
  end

  it "rwm/rails: Rwm.require_libs works" do
    expect(run_alone(%(require "rwm/rails"; Rwm.resolved_libs << "set"; Rwm.require_libs; puts Rwm.libs_required?))).to eq("true\n")
  end

  it "rwm/gemfile: Rwm.lib_path works once the root is known" do
    expect(run_alone(%(require "rwm/gemfile"; Rwm.workspace_root = "/ws"; puts Rwm.lib_path("auth")))).to eq("/ws/libs/auth/lib\n")
  end

  it "rwm/rake: cacheable_task defines a task and records it" do
    script = %(require "rwm/rake"; cacheable_task(:spec) { }; puts [Rake::Task.task_defined?("spec"), Rwm::RakeCache.declarations.keys].inspect)
    expect(run_alone(script)).to eq(%([true, ["spec"]]\n))
  end
end
