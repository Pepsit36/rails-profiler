# frozen_string_literal: true

require "spec_helper"
require "tmpdir"
require "profiler/mcp/tools/set_env_var"
require "profiler/mcp/tools/delete_env_var"
require "profiler/mcp/tools/reset_env_var"
require "profiler/mcp/tools/reset_all_env_vars"

# The local MCP tools write to the overrides file and ENV themselves: config.env_editor and
# config.env_write_allowlist have to stop them too, and answer with an error, not an exception.
RSpec.describe "The env editor mode and write allow list in the MCP tools" do
  let(:tmp_dir) { Dir.mktmpdir }
  let(:store) { Profiler::EnvOverrideStore.new }
  let(:names) { %w[PROFILER_MCP_FLAG PROFILER_MCP_OTHER] }
  let(:tools) { Profiler::MCP::Tools }

  def text(result)
    result.is_a?(::MCP::Tool::Response) ? result.content.first[:text] : result.first[:text]
  end

  def error?(result)
    result.is_a?(::MCP::Tool::Response) && result.error?
  end

  def plant_override(name, value)
    store.set(name, value)
    ENV[name] = value
  end

  around do |example|
    saved = ENV.to_h.slice(*names)
    example.run
  ensure
    names.each { |name| saved.key?(name) ? ENV[name] = saved[name] : ENV.delete(name) }
    Profiler.instance_variable_set(:@env_override_store, nil)
    FileUtils.rm_rf(tmp_dir)
  end

  before do
    Profiler.configure do |c|
      c.enabled = true
      c.tmp_path = Pathname.new(tmp_dir)
    end
    Profiler.instance_variable_set(:@env_override_store, store)
    names.each { |name| ENV[name] = "original" }
  end

  context "with the default :write mode" do
    it "sets, resets and deletes as before" do
      expect(text(tools::SetEnvVar.call("key" => "PROFILER_MCP_FLAG", "value" => "changed"))).to include("Set")
      expect(ENV["PROFILER_MCP_FLAG"]).to eq("changed")

      tools::ResetEnvVar.call("key" => "PROFILER_MCP_FLAG")
      expect(ENV["PROFILER_MCP_FLAG"]).to eq("original")

      tools::DeleteEnvVar.call("key" => "PROFILER_MCP_FLAG")
      expect(ENV).not_to have_key("PROFILER_MCP_FLAG")
    end
  end

  %i[read off].each do |mode|
    context "with env_editor = :#{mode}" do
      before do
        plant_override("PROFILER_MCP_OTHER", "changed")
        Profiler.configure { |c| c.env_editor = mode }
      end

      it "refuses set_env_var with an error and changes nothing" do
        result = tools::SetEnvVar.call("key" => "PROFILER_MCP_FLAG", "value" => "changed")

        expect(error?(result)).to be(true)
        expect(text(result)).to include("config.env_editor", "PROFILER_MCP_FLAG was left unchanged")
        expect(ENV["PROFILER_MCP_FLAG"]).to eq("original")
        expect(store.all_overrides.keys).to eq(["PROFILER_MCP_OTHER"])
      end

      it "refuses set_env_var with an empty value, which deletes" do
        result = tools::SetEnvVar.call("key" => "PROFILER_MCP_FLAG", "value" => "")

        expect(error?(result)).to be(true)
        expect(ENV["PROFILER_MCP_FLAG"]).to eq("original")
      end

      it "refuses delete_env_var with an error and changes nothing" do
        result = tools::DeleteEnvVar.call("key" => "PROFILER_MCP_FLAG")

        expect(error?(result)).to be(true)
        expect(text(result)).to include("config.env_editor")
        expect(ENV["PROFILER_MCP_FLAG"]).to eq("original")
        expect(store.all_overrides.keys).to eq(["PROFILER_MCP_OTHER"])
      end

      it "refuses reset_env_var and keeps the override" do
        result = tools::ResetEnvVar.call("key" => "PROFILER_MCP_OTHER")

        expect(error?(result)).to be(true)
        expect(text(result)).to include("config.env_editor")
        expect(ENV["PROFILER_MCP_OTHER"]).to eq("changed")
        expect(store.all_overrides).to have_key("PROFILER_MCP_OTHER")
      end

      it "refuses reset_all_env_vars and keeps the overrides" do
        result = tools::ResetAllEnvVars.call({})

        expect(error?(result)).to be(true)
        expect(text(result)).to include("config.env_editor", "nothing was changed")
        expect(ENV["PROFILER_MCP_OTHER"]).to eq("changed")
        expect(store.all_overrides).to have_key("PROFILER_MCP_OTHER")
      end
    end
  end

  context "with env_write_allowlist" do
    before { Profiler.configure { |c| c.env_write_allowlist = ["PROFILER_MCP_FLAG"] } }

    it "sets a listed variable" do
      result = tools::SetEnvVar.call("key" => "PROFILER_MCP_FLAG", "value" => "changed")

      expect(error?(result)).to be(false)
      expect(ENV["PROFILER_MCP_FLAG"]).to eq("changed")
    end

    it "refuses set_env_var and delete_env_var for a variable that is not listed" do
      set = tools::SetEnvVar.call("key" => "PROFILER_MCP_OTHER", "value" => "changed")
      deleted = tools::DeleteEnvVar.call("key" => "PROFILER_MCP_OTHER")

      [set, deleted].each do |result|
        expect(error?(result)).to be(true)
        expect(text(result)).to include("PROFILER_MCP_OTHER", "config.env_write_allowlist")
      end
      expect(ENV["PROFILER_MCP_OTHER"]).to eq("original")
      expect(store.all_overrides).to be_empty
    end

    it "refuses reset_env_var for a variable that is not listed and keeps its override" do
      plant_override("PROFILER_MCP_OTHER", "changed")

      result = tools::ResetEnvVar.call("key" => "PROFILER_MCP_OTHER")

      expect(error?(result)).to be(true)
      expect(ENV["PROFILER_MCP_OTHER"]).to eq("changed")
      expect(store.all_overrides).to have_key("PROFILER_MCP_OTHER")
    end

    it "resets only the listed overrides with reset_all_env_vars and names the others" do
      plant_override("PROFILER_MCP_FLAG", "changed")
      plant_override("PROFILER_MCP_OTHER", "changed")

      result = tools::ResetAllEnvVars.call({})

      expect(error?(result)).to be(false)
      expect(text(result)).to include("Reset 1 environment variable", "PROFILER_MCP_OTHER")
      expect(ENV["PROFILER_MCP_FLAG"]).to eq("original")
      expect(ENV["PROFILER_MCP_OTHER"]).to eq("changed")
      expect(store.all_overrides["PROFILER_MCP_OTHER"]["value"]).to eq("changed")
    end
  end
end
