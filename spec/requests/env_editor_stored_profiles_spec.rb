# frozen_string_literal: true

require "spec_helper"
require_relative "../support/rails_app"

# A profile recorded while env_editor was :write holds ENV values. Once the mode is :off, no path
# that displays a profile shows them; the stored profile is not changed, so they show again when
# the mode does.
RSpec.describe "Stored profiles and env_editor = :off", type: :request do
  include Rack::Test::Methods

  let(:local) { { "REMOTE_ADDR" => "127.0.0.1", "HTTP_HOST" => "localhost" } }
  let(:storage) { Profiler::Storage::MemoryStore.new }
  let(:planted) { "stored-env-value-5521" }
  let(:env_data) { { "variables" => { "PROFILER_STORED_VAR" => planted }, "total" => 1 } }

  def app
    Rails.application
  end

  def save_profile(attrs)
    profile = build_profile(attrs)
    storage.save(profile.token, profile)
    profile
  end

  before do
    Profiler.configure do |config|
      config.enabled = true
      config.collectors = []
      config.track_http = false
    end
    Profiler.instance_variable_set(:@storage, storage)
  end

  { "job" => "jobs", "console" => "console", "test" => "tests" }.each do |type, path|
    it "hides the values of a stored #{type} profile in :off and shows them again after" do
      profile = save_profile(profile_type: type, method: type.upcase, collectors_data: { "env" => env_data })

      get "/_profiler/api/#{path}/#{profile.token}", {}, local
      expect(last_response.body).to include(planted)

      Profiler.configuration.env_editor = :off
      get "/_profiler/api/#{path}/#{profile.token}", {}, local
      expect(last_response.status).to eq(200)
      expect(last_response.body).not_to include(planted)
      expect(JSON.parse(last_response.body)["collectors_data"]["env"]).to include("variables" => {}, "editor" => "off")

      Profiler.configuration.env_editor = :read
      get "/_profiler/api/#{path}/#{profile.token}", {}, local
      expect(last_response.body).to include(planted)
    end
  end

  it "hides the values of a stored profile on the profile API and the toolbar data in :off" do
    profile = save_profile(collectors_data: { "env" => env_data.merge("variables" => { "PROFILER_STORED_VAR" => planted }) })
    Profiler.configuration.env_editor = :off

    get "/_profiler/api/profiles/#{profile.token}", {}, local
    expect(last_response.body).not_to include(planted)

    get "/_profiler/api/toolbar/#{profile.token}", {}, local
    expect(last_response.body).not_to include(planted)
  end

  it "hides the values in a whole page of profiles in :off" do
    save_profile(profile_type: "job", method: "JOB", collectors_data: { "env" => env_data })
    Profiler.configuration.env_editor = :off

    get "/_profiler/api/jobs", {}, local

    expect(last_response.status).to eq(200)
    expect(last_response.body).not_to include(planted)
  end
end
