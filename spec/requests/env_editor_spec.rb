# frozen_string_literal: true

require "spec_helper"
require "tmpdir"
require_relative "../support/rails_app"

# config.env_editor and config.env_write_allowlist through the real controller stack. A refused
# write must leave ENV and the overrides file as they were.
RSpec.describe "The env editor mode and write allow list", type: :request do
  include Rack::Test::Methods

  let(:local) { { "REMOTE_ADDR" => "127.0.0.1", "HTTP_HOST" => "localhost" } }
  let(:writing) { local.merge("HTTP_X_PROFILER_REQUEST" => "1") }
  let(:tmp_dir) { Dir.mktmpdir }
  let(:names) { %w[PROFILER_SPEC_FLAG PROFILER_SPEC_FEATURE_A PROFILER_SPEC_OTHER] }

  def app
    Rails.application
  end

  def json
    JSON.parse(last_response.body)
  end

  def overrides
    Profiler.env_override_store.all_overrides
  end

  def configure_editor(**settings)
    Profiler.configure { |config| settings.each { |name, value| config.public_send("#{name}=", value) } }
  end

  # An override already in force, as a previous write in :write mode would have left it.
  def plant_override(name, value)
    Profiler.env_override_store.set(name, value)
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
    Profiler.configure do |config|
      config.enabled = true
      config.collectors = []
      config.track_http = false
      config.tmp_path = Pathname.new(tmp_dir)
    end
    Profiler.instance_variable_set(:@env_override_store, nil)
    names.each { |name| ENV[name] = "original" }
  end

  it "writes by default, as before the setting existed" do
    patch "/_profiler/api/env_vars", { key: "PROFILER_SPEC_FLAG", value: "changed" }, writing

    expect(last_response.status).to eq(200)
    expect(ENV["PROFILER_SPEC_FLAG"]).to eq("changed")
    expect(overrides["PROFILER_SPEC_FLAG"]["value"]).to eq("changed")
  end

  %i[read off].each do |mode|
    context "with env_editor = :#{mode}" do
      before { configure_editor(env_editor: mode) }

      it "refuses to set a variable and changes nothing" do
        patch "/_profiler/api/env_vars", { key: "PROFILER_SPEC_FLAG", value: "changed" }, writing

        expect(last_response.status).to eq(403)
        expect(json["editor"]).to eq(mode.to_s)
        expect(json["error"]).to include("config.env_editor")
        expect(ENV["PROFILER_SPEC_FLAG"]).to eq("original")
        expect(overrides).to be_empty
      end

      it "refuses to delete a variable and changes nothing" do
        patch "/_profiler/api/env_vars", { key: "PROFILER_SPEC_FLAG", value: "" }, writing

        expect(last_response.status).to eq(403)
        expect(ENV["PROFILER_SPEC_FLAG"]).to eq("original")
        expect(overrides).to be_empty
      end

      it "refuses to reset one override and keeps it" do
        plant_override("PROFILER_SPEC_FLAG", "changed")

        delete "/_profiler/api/env_vars/reset?key=PROFILER_SPEC_FLAG", {}, writing

        expect(last_response.status).to eq(403)
        expect(json["editor"]).to eq(mode.to_s)
        expect(ENV["PROFILER_SPEC_FLAG"]).to eq("changed")
        expect(overrides["PROFILER_SPEC_FLAG"]["value"]).to eq("changed")
      end

      it "refuses to reset all the overrides and keeps them" do
        plant_override("PROFILER_SPEC_FLAG", "changed")
        plant_override("PROFILER_SPEC_OTHER", "changed")

        delete "/_profiler/api/env_vars/reset_all", {}, writing

        expect(last_response.status).to eq(403)
        expect(json["error"]).to include("config.env_editor")
        expect(ENV.values_at("PROFILER_SPEC_FLAG", "PROFILER_SPEC_OTHER")).to eq(%w[changed changed])
        expect(overrides.keys).to contain_exactly("PROFILER_SPEC_FLAG", "PROFILER_SPEC_OTHER")
      end
    end
  end

  context "with env_write_allowlist" do
    before { configure_editor(env_write_allowlist: ["PROFILER_SPEC_FLAG", /\APROFILER_SPEC_FEATURE_/]) }

    it "writes a variable listed by name" do
      patch "/_profiler/api/env_vars", { key: "PROFILER_SPEC_FLAG", value: "changed" }, writing

      expect(last_response.status).to eq(200)
      expect(ENV["PROFILER_SPEC_FLAG"]).to eq("changed")
    end

    it "writes a variable that matches a listed pattern" do
      patch "/_profiler/api/env_vars", { key: "PROFILER_SPEC_FEATURE_A", value: "changed" }, writing

      expect(last_response.status).to eq(200)
      expect(ENV["PROFILER_SPEC_FEATURE_A"]).to eq("changed")
    end

    it "refuses a variable that is not listed and changes nothing" do
      patch "/_profiler/api/env_vars", { key: "PROFILER_SPEC_OTHER", value: "changed" }, writing

      expect(last_response.status).to eq(403)
      expect(json["error"]).to include("PROFILER_SPEC_OTHER", "config.env_write_allowlist")
      expect(ENV["PROFILER_SPEC_OTHER"]).to eq("original")
      expect(overrides).to be_empty
    end

    it "refuses to delete a variable that is not listed" do
      patch "/_profiler/api/env_vars", { key: "PROFILER_SPEC_OTHER", value: "" }, writing

      expect(last_response.status).to eq(403)
      expect(ENV["PROFILER_SPEC_OTHER"]).to eq("original")
    end

    it "refuses to reset a variable that is not listed and keeps its override" do
      plant_override("PROFILER_SPEC_OTHER", "changed")

      delete "/_profiler/api/env_vars/reset?key=PROFILER_SPEC_OTHER", {}, writing

      expect(last_response.status).to eq(403)
      expect(ENV["PROFILER_SPEC_OTHER"]).to eq("changed")
      expect(overrides).to have_key("PROFILER_SPEC_OTHER")
    end

    it "resets a listed variable" do
      plant_override("PROFILER_SPEC_FLAG", "changed")

      delete "/_profiler/api/env_vars/reset?key=PROFILER_SPEC_FLAG", {}, writing

      expect(last_response.status).to eq(200)
      expect(ENV["PROFILER_SPEC_FLAG"]).to eq("original")
    end

    it "resets only the listed overrides on reset_all and names the others" do
      plant_override("PROFILER_SPEC_FLAG", "changed")
      plant_override("PROFILER_SPEC_OTHER", "changed")

      delete "/_profiler/api/env_vars/reset_all", {}, writing

      expect(last_response.status).to eq(200)
      expect(json["skipped"]).to eq(["PROFILER_SPEC_OTHER"])
      expect(ENV["PROFILER_SPEC_FLAG"]).to eq("original")
      expect(ENV["PROFILER_SPEC_OTHER"]).to eq("changed")
      expect(overrides["PROFILER_SPEC_OTHER"]["value"]).to eq("changed")
    end

    it "checks the list before the key policy" do
      patch "/_profiler/api/env_vars", { key: "RAILS_ENV", value: "production" }, writing

      expect(last_response.status).to eq(403)
      expect(ENV["RAILS_ENV"]).not_to eq("production")
    end

    it "still applies the key policy to a listed name" do
      configure_editor(env_write_allowlist: ["DATABASE_URL"])
      saved = ENV.fetch("DATABASE_URL", nil)

      patch "/_profiler/api/env_vars", { key: "DATABASE_URL", value: "postgres://elsewhere" }, writing

      expect(last_response.status).to eq(422)
      expect(ENV.fetch("DATABASE_URL", nil)).to eq(saved)
    end

    it "does not restrict reading" do
      get "/_profiler/api/env_vars", {}, local

      expect(last_response.status).to eq(200)
      expect(json["variables"]).to have_key("PROFILER_SPEC_OTHER")
    end

    it "lists in writable the returned variables a write would accept" do
      get "/_profiler/api/env_vars", {}, local

      expect(json["editor"]).to eq("write")
      expect(json["writable"]).to contain_exactly("PROFILER_SPEC_FLAG", "PROFILER_SPEC_FEATURE_A")
    end
  end

  describe "GET /_profiler/api/env_vars by mode" do
    it "refuses with 403 in :off and shows no value" do
      configure_editor(env_editor: :off)

      get "/_profiler/api/env_vars", {}, local

      expect(last_response.status).to eq(403)
      expect(json).to eq("error" => json["error"], "editor" => "off")
      expect(json["error"]).to include("config.env_editor")
      expect(last_response.body).not_to include("original")
    end

    it "serves the variables, masked, and no write permission in :read" do
      configure_editor(env_editor: :read, env_allowlist: %w[PROFILER_SPEC_FLAG])

      get "/_profiler/api/env_vars", {}, local

      expect(last_response.status).to eq(200)
      expect(json["editor"]).to eq("read")
      expect(json["writable"]).to eq([])
      expect(json["variables"]["PROFILER_SPEC_FLAG"]).to eq("original")
      expect(json["variables"]["PROFILER_SPEC_OTHER"]).to eq(Profiler::Redaction::MASK)
    end

    it "serves the variables and the writable ones in :write" do
      get "/_profiler/api/env_vars", {}, local

      expect(last_response.status).to eq(200)
      expect(json["editor"]).to eq("write")
      expect(json["writable"]).to include("PROFILER_SPEC_FLAG")
    end

    it "closes when the setting holds an invalid value" do
      Profiler.configuration.instance_variable_set(:@env_editor, :bogus)

      get "/_profiler/api/env_vars", {}, local
      expect(last_response.status).to eq(403)

      patch "/_profiler/api/env_vars", { key: "PROFILER_SPEC_FLAG", value: "changed" }, writing
      expect(last_response.status).to eq(403)
      expect(ENV["PROFILER_SPEC_FLAG"]).to eq("original")
    end
  end

  describe "GET /_profiler/api/env_vars" do
    it "keeps variables a name to value Hash and adds the mode and writable" do
      get "/_profiler/api/env_vars", {}, local

      expect(json.keys).to include("variables", "total", "overrides", "editor", "writable")
      expect(json["variables"].values).to all(be_a(String))
      expect(json["total"]).to eq(json["variables"].size)
      expect(json["editor"]).to eq("write")
    end

    it "leaves out of writable the variables the key policy protects" do
      get "/_profiler/api/env_vars", {}, local

      expect(json["writable"]).to include("PROFILER_SPEC_FLAG")
      expect(json["writable"]).not_to include("RAILS_ENV", "PATH")
    end
  end

  describe "secret names with env_allowlist = :all" do
    let(:mask) { Profiler::Redaction::MASK }
    let(:secrets) { %w[PROFILER_SPEC_API_KEY PROFILER_SPEC_DATABASE_URL APIKEY] }

    around do |example|
      saved = ENV.to_h.slice(*secrets)
      secrets.each { |name| ENV[name] = "planted-secret" }
      example.run
    ensure
      secrets.each { |name| saved.key?(name) ? ENV[name] = saved[name] : ENV.delete(name) }
    end

    before { configure_editor(env_allowlist: :all) }

    it "masks them while showing the other variables" do
      get "/_profiler/api/env_vars", {}, local

      expect(json["variables"].values_at(*secrets)).to all(eq(mask))
      expect(json["variables"]["PROFILER_SPEC_FLAG"]).to eq("original")
    end

    it "shows them again when redact_sensitive_data is off" do
      configure_editor(redact_sensitive_data: false)

      get "/_profiler/api/env_vars", {}, local

      expect(json["variables"]["PROFILER_SPEC_DATABASE_URL"]).to eq("planted-secret")
    end

    it "still lets a new value be written to a masked variable" do
      patch "/_profiler/api/env_vars", { key: "PROFILER_SPEC_API_KEY", value: "new-secret" }, writing

      expect(last_response.status).to eq(200)
      expect(json["value"]).to eq(mask)
      expect(ENV["PROFILER_SPEC_API_KEY"]).to eq("new-secret")
    end

    it "refuses the mask itself as a value" do
      patch "/_profiler/api/env_vars", { key: "PROFILER_SPEC_API_KEY", value: mask }, writing

      expect(last_response.status).to eq(422)
      expect(ENV["PROFILER_SPEC_API_KEY"]).to eq("planted-secret")
    end
  end
end
