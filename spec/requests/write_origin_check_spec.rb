# frozen_string_literal: true

require "spec_helper"
require "tmpdir"
require_relative "../support/rails_app"

# An Origin on a write has to be the profiler's own, a browser extension's (chrome-extension: and
# moz-extension:) or one listed by name in cors_allowed_origins, whatever api_forgery_protection
# says. Exercised on the env vars API, which changes ENV.
RSpec.describe "Origin check on the profiler's writes", type: :request do
  include Rack::Test::Methods

  let(:key) { "PROFILER_SPEC_ORIGIN" }
  let(:tmp_dir) { Dir.mktmpdir }
  let(:overrides_file) { File.join(tmp_dir, "env_overrides.json") }
  let(:base) { { "REMOTE_ADDR" => "127.0.0.1", "HTTP_HOST" => "localhost:3000" } }
  let(:forgery) { { "HTTP_X_PROFILER_REQUEST" => "1" } }
  let(:foreign) { "https://evil.example" }

  def app
    Rails.application
  end

  around do |example|
    saved = ENV.fetch(key, nil)
    ENV[key] = "original"
    example.run
  ensure
    saved.nil? ? ENV.delete(key) : ENV[key] = saved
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
  end

  def write(verb, env)
    case verb
    when :put then put "/_profiler/api/env_vars", { key: key, value: "changed" }, env
    when :reset then delete "/_profiler/api/env_vars/reset?key=#{key}", {}, env
    when :reset_all then delete "/_profiler/api/env_vars/reset_all", {}, env
    end
  end

  def seed_override
    Profiler.env_override_store.set(key, "seeded")
    ENV[key] = "seeded"
  end

  %i[put reset reset_all].each do |verb|
    describe "#{verb} on the env vars API" do
      before { seed_override unless verb == :put }

      def untouched_state
        [ENV.fetch(key, nil), File.exist?(overrides_file) ? File.read(overrides_file) : nil]
      end

      it "accepts a request without Origin" do
        write(verb, base.merge(forgery))
        expect(last_response.status).to eq(200)
      end

      it "accepts the profiler's own Origin" do
        write(verb, base.merge(forgery, "HTTP_ORIGIN" => "http://localhost:3000"))
        expect(last_response.status).to eq(200)
      end

      it "accepts the profiler's own https Origin behind a TLS proxy" do
        write(verb, base.merge(forgery, "HTTP_ORIGIN" => "https://localhost:3000"))
        expect(last_response.status).to eq(200)
      end

      [
        ["a third-party Origin", { "HTTP_ORIGIN" => "https://evil.example" }],
        ["the same host on another port", { "HTTP_ORIGIN" => "http://localhost:9999" }],
        ["Origin: null", { "HTTP_ORIGIN" => "null" }],
        ["a web host that embeds the extension scheme", { "HTTP_ORIGIN" => "https://chrome-extension.evil.example" }],
        ["a web host starting with the extension scheme", { "HTTP_ORIGIN" => "https://chrome-extension://abc" }],
        ["an uppercase extension scheme", { "HTTP_ORIGIN" => "Chrome-Extension://abc" }],
        ["a neighbouring scheme", { "HTTP_ORIGIN" => "safari-web-extension://abc" }],
        ["an extension scheme with a path", { "HTTP_ORIGIN" => "chrome-extension://abc/evil" }],
        ["an extension scheme with userinfo", { "HTTP_ORIGIN" => "chrome-extension://abc@evil.example" }],
        ["an extension scheme without an id", { "HTTP_ORIGIN" => "chrome-extension://" }],
        ["the profiler's host with a path", { "HTTP_ORIGIN" => "http://localhost:3000/evil" }],
        ["the profiler's host with a trailing slash", { "HTTP_ORIGIN" => "http://localhost:3000/" }],
        ["the profiler's host with user information", { "HTTP_ORIGIN" => "http://user:pass@localhost:3000" }],
        ["the profiler's host with a query", { "HTTP_ORIGIN" => "http://localhost:3000?x=1" }]
      ].each do |label, origin|
        it "refuses #{label}, with the forgery header, and changes nothing" do
          before_state = untouched_state
          write(verb, base.merge(forgery, origin))
          expect(last_response.status).to eq(403)
          expect(JSON.parse(last_response.body)["error"])
            .to eq("Cross-origin request refused: Origin #{origin["HTTP_ORIGIN"]} is not allowed")
          expect(untouched_state).to eq(before_state)
        end
      end

      %w[chrome-extension://abc moz-extension://abc].each do |extension_origin|
        it "accepts the #{extension_origin} Origin by default" do
          write(verb, base.merge(forgery, "HTTP_ORIGIN" => extension_origin))
          expect(last_response.status).to eq(200)
        end
      end

      it "refuses a third-party Origin with the forgery header, without relying on the CSRF check" do
        before_state = untouched_state
        write(verb, base.merge(forgery, "HTTP_ORIGIN" => foreign))
        expect(last_response.status).to eq(403)
        expect(JSON.parse(last_response.body)["error"]).to include("Cross-origin request refused")
        expect(untouched_state).to eq(before_state)
      end

      it "refuses a third-party Origin without the forgery header" do
        before_state = untouched_state
        write(verb, base.merge("HTTP_ORIGIN" => foreign))
        expect(last_response.status).to eq(403)
        expect(untouched_state).to eq(before_state)
      end

      it "refuses a third-party Origin with api_forgery_protection off" do
        Profiler.configuration.api_forgery_protection = false
        before_state = untouched_state
        write(verb, base.merge("HTTP_ORIGIN" => foreign))
        expect(last_response.status).to eq(403)
        expect(untouched_state).to eq(before_state)
      end

      it "still accepts a request without Origin with api_forgery_protection off" do
        Profiler.configuration.api_forgery_protection = false
        write(verb, base)
        expect(last_response.status).to eq(200)
      end

      it "refuses a third-party Origin although CORS is open with a wildcard" do
        Profiler.configure do |config|
          config.extension_cors_enabled = true
          config.cors_allowed_origins = ["*"]
        end
        before_state = untouched_state
        write(verb, base.merge(forgery, "HTTP_ORIGIN" => foreign))
        expect(last_response.status).to eq(403)
        expect(untouched_state).to eq(before_state)
      end

      it "accepts an Origin listed by name" do
        Profiler.configure do |config|
          config.extension_cors_enabled = true
          config.cors_allowed_origins = [foreign]
        end
        write(verb, base.merge(forgery, "HTTP_ORIGIN" => foreign))
        expect(last_response.status).to eq(200)
      end

      it "accepts an Origin listed by name even without extension_cors_enabled" do
        Profiler.configuration.cors_allowed_origins = [foreign]
        write(verb, base.merge(forgery, "HTTP_ORIGIN" => foreign))
        expect(last_response.status).to eq(200)
      end
    end
  end

  it "does not apply to a read with a third-party Origin" do
    get "/_profiler/api/env_vars", {}, base.merge("HTTP_ORIGIN" => foreign)
    expect(last_response.status).to eq(200)
  end

  it "covers a POST turned into a DELETE by _method" do
    seed_override
    before_state = [ENV.fetch(key, nil), File.read(overrides_file)]
    post "/_profiler/api/env_vars/reset_all", { _method: "delete" },
         base.merge(forgery, "HTTP_ORIGIN" => foreign)
    expect(last_response.status).to eq(403)
    expect([ENV.fetch(key, nil), File.read(overrides_file)]).to eq(before_state)
  end

  it "refuses a DELETE on a clear route with a hostile Origin" do
    delete "/_profiler/api/profiles/clear", {}, base.merge(forgery, "HTTP_ORIGIN" => foreign)
    expect(last_response.status).to eq(403)
    expect(JSON.parse(last_response.body)["error"]).to include("Cross-origin request refused")
  end

  it "refuses a POST on ajax/link with a hostile Origin" do
    post "/_profiler/api/ajax/link", { parent: "a", child: "b" }, base.merge(forgery, "HTTP_ORIGIN" => foreign)
    expect(last_response.status).to eq(403)
    expect(JSON.parse(last_response.body)["error"]).to include("Cross-origin request refused")
  end
end
