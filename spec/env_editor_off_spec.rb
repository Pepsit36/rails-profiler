# frozen_string_literal: true

require "spec_helper"
require "tmpdir"
require "profiler/collectors/env_collector"
require "profiler/process_snapshot"
require "profiler/mcp/tools/list_env_vars"
require "profiler/mcp/tools/get_profile_detail"

# With config.env_editor = :off no ENV value comes out of the profiler: not through the Env
# collector, the profile as it is displayed, the get_profile tool nor list_env_vars (locally or
# through a slave). :read and :write show what the masking lets through.
RSpec.describe "config.env_editor = :off" do
  let(:tmp_dir) { Dir.mktmpdir }
  let(:planted) { "planted-env-value-8841" }

  def text(result)
    result.is_a?(::MCP::Tool::Response) ? result.content.first[:text] : result.first[:text]
  end

  around do |example|
    saved = ENV["PROFILER_OFF_VISIBLE"]
    ENV["PROFILER_OFF_VISIBLE"] = planted
    example.run
  ensure
    saved.nil? ? ENV.delete("PROFILER_OFF_VISIBLE") : ENV["PROFILER_OFF_VISIBLE"] = saved
    Profiler.instance_variable_set(:@env_override_store, nil)
    FileUtils.rm_rf(tmp_dir)
  end

  before do
    Profiler.configure do |c|
      c.enabled = true
      c.tmp_path = Pathname.new(tmp_dir)
      c.env_allowlist = %w[PROFILER_OFF_VISIBLE]
    end
    Profiler.instance_variable_set(:@env_override_store, nil)
  end

  describe "the Env collector" do
    it "collects no value for a job in :off and says why" do
      Profiler.configuration.env_editor = :off
      profile = build_job_profile
      Profiler::Collectors::EnvCollector.new(profile).collect

      data = profile.collector_data("env")
      expect(data.to_json).not_to include(planted)
      expect(data[:editor]).to eq("off")
      expect(data[:total]).to eq(0)
    end

    %i[read write].each do |mode|
      it "collects the masked variables of a job in :#{mode}" do
        Profiler.configuration.env_editor = mode
        profile = build_job_profile
        Profiler::Collectors::EnvCollector.new(profile).collect

        expect(profile.collector_data("env")[:variables]["PROFILER_OFF_VISIBLE"]).to eq(planted)
      end
    end

    it "keeps an HTTP profile free of values whatever the mode" do
      Profiler.configuration.env_editor = :off
      profile = build_profile
      Profiler::Collectors::EnvCollector.new(profile).collect

      expect(profile.collector_data("env")).not_to have_key(:variables)
    end
  end

  describe "ProcessSnapshot.hydrate" do
    it "puts no value in an HTTP profile in :off" do
      Profiler.configuration.env_editor = :off
      profile = build_profile(collectors_data: { "env" => { "scope" => "process" } })
      Profiler::ProcessSnapshot.hydrate(profile)

      data = profile.collector_data("env")
      expect(data.to_json).not_to include(planted)
      expect(data).to include("variables" => {}, "total" => 0, "editor" => "off")
    end

    it "puts the masked variables in :read" do
      Profiler.configuration.env_editor = :read
      profile = build_profile(collectors_data: { "env" => { "scope" => "process" } })
      Profiler::ProcessSnapshot.hydrate(profile)

      expect(profile.collector_data("env")["variables"]["PROFILER_OFF_VISIBLE"]).to eq(planted)
    end
  end

  describe "a profile recorded in :write" do
    let(:storage) { Profiler::Storage::MemoryStore.new }
    let(:stored_env) { { "variables" => { "PROFILER_OFF_VISIBLE" => planted }, "total" => 1 } }

    %w[job http].each do |type|
      it "shows no value of a stored #{type} profile in :off, and shows them again in :write" do
        profile = build_profile(profile_type: type, collectors_data: { "env" => stored_env })
        storage.save(profile.token, profile)
        Profiler.configuration.env_editor = :off

        hidden = storage.load(profile.token)
        Profiler::ProcessSnapshot.hydrate(hidden)
        expect(hidden.collector_data("env").to_json).not_to include(planted)
        expect(hidden.collector_data("env")).to include("variables" => {}, "total" => 0, "editor" => "off")

        Profiler.configuration.env_editor = :write
        expect(storage.load(profile.token).collector_data("env")["variables"]).to eq("PROFILER_OFF_VISIBLE" => planted)
      end
    end

    it "is left alone by hide_env in :read and :write" do
      profile = build_job_profile.tap { |p| p.add_collector_data("env", stored_env) }
      Profiler.configuration.env_editor = :read

      Profiler::ProcessSnapshot.hide_env(profile)

      expect(profile.collector_data("env")["variables"]).to eq("PROFILER_OFF_VISIBLE" => planted)
    end

    it "is not listed by get_profile in :off" do
      profile = build_profile(collectors_data: { "env" => stored_env })
      Profiler.configuration.env_editor = :off

      lines = Profiler::MCP::Tools::GetProfileDetail.section_env(profile, "env_filter" => "PROFILER").join("\n")

      expect(lines).to include("config.env_editor is :off")
      expect(lines).not_to include(planted)
    end
  end

  describe "the toolbar summary" do
    it "gives neither a count nor a name in :off, and does not read ENV" do
      Profiler.configuration.env_editor = :off
      expect(ENV).not_to receive(:size)

      summary = Profiler::Collectors::EnvCollector.new(build_profile).toolbar_summary

      expect(summary).to eq(text: "disabled", color: "gray")
    end

    it "counts the variables in :read and :write" do
      expect(Profiler::Collectors::EnvCollector.new(build_profile).toolbar_summary[:text]).to eq("#{ENV.size} vars")
    end
  end

  describe "the get_profile tool" do
    it "says the variables are not shown for a profile collected in :off" do
      profile = build_profile(collectors_data: { "env" => { "editor" => "off", "variables" => {}, "total" => 0 } })

      lines = Profiler::MCP::Tools::GetProfileDetail.section_env(profile, "env_filter" => "PROFILER").join("\n")

      expect(lines).to include("config.env_editor is :off")
      expect(lines).not_to include(planted)
    end
  end

  describe "the list_env_vars tool" do
    let(:tool) { Profiler::MCP::Tools::ListEnvVars }

    it "answers an error and no value in :off, with and without include_all" do
      Profiler.configuration.env_editor = :off

      [{}, { "include_all" => true }].each do |params|
        result = tool.call(params)
        expect(result).to be_error
        expect(text(result)).to include("config.env_editor")
        expect(text(result)).not_to include(planted)
      end
    end

    it "does not ask a slave in :off" do
      Profiler.configuration.env_editor = :off
      expect(Profiler::MCP::SlaveSupport).not_to receive(:with_slave_proxy)

      expect(tool.call("slave" => "payment", "include_all" => true)).to be_error
    end

    %i[read write].each do |mode|
      it "lists the masked variables in :#{mode}" do
        Profiler.configuration.env_editor = mode

        expect(text(tool.call("include_all" => true, "filter" => "PROFILER_OFF"))).to include(planted)
      end
    end
  end
end
