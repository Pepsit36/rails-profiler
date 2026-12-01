# frozen_string_literal: true

require "spec_helper"

RSpec.describe Profiler::EnvEditor do
  describe "config.env_editor" do
    it "defaults to :write" do
      expect(Profiler.configuration.env_editor).to eq(:write)
      expect(described_class.mode).to eq(:write)
    end

    %i[off read write].each do |mode|
      it "accepts :#{mode} and its String form" do
        Profiler.configuration.env_editor = mode.to_s
        expect(Profiler.configuration.env_editor).to eq(mode)
      end
    end

    it "refuses another value and lists the permitted ones" do
      expect { Profiler.configuration.env_editor = :readonly }
        .to raise_error(ArgumentError, /config\.env_editor must be one of :off, :read, :write, got :readonly/)
    end

    it "keeps the previous mode after a refused value" do
      Profiler.configuration.env_editor = :read
      expect { Profiler.configuration.env_editor = nil }.to raise_error(ArgumentError)
      expect(Profiler.configuration.env_editor).to eq(:read)
    end
  end

  describe ".refusal" do
    it "is nil in :write mode with no allow list" do
      expect(described_class.refusal("ANYTHING")).to be_nil
      expect(described_class).to be_writable("ANYTHING")
    end

    it "names config.env_editor in :read and :off" do
      %i[read off].each do |mode|
        Profiler.configuration.env_editor = mode
        expect(described_class.refusal("ANYTHING")).to include("config.env_editor = :#{mode}")
      end
    end

    it "checks the mode before the allow list" do
      Profiler.configuration.env_editor = :read
      Profiler.configuration.env_write_allowlist = ["LISTED"]
      expect(described_class.refusal("LISTED")).to include("config.env_editor")
    end

    it "names the variable and config.env_write_allowlist for a name that is not listed" do
      Profiler.configuration.env_write_allowlist = ["LISTED"]
      expect(described_class.refusal("OTHER")).to include("OTHER", "config.env_write_allowlist")
      expect(described_class.refusal("LISTED")).to be_nil
    end

    it "uses the syntax of env_allowlist: names, Regexps and :all" do
      Profiler.configuration.env_write_allowlist = [/\AFEATURE_/]
      expect(described_class).to be_writable("FEATURE_X")
      expect(described_class).not_to be_writable("OTHER")

      Profiler.configuration.env_write_allowlist = :all
      expect(described_class).to be_writable("OTHER")
    end

    it "lets an empty list refuse every name" do
      Profiler.configuration.env_write_allowlist = []
      expect(described_class).not_to be_writable("OTHER")
    end
  end

  describe "Profiler::Redaction::SECRET_ENV_NAME" do
    %w[KEY API_KEY SECRET SECRET_KEY_BASE GITHUB_TOKEN DB_PASSWORD DB_PASSWD DATABASE_URL
       REPLICA_DATABASE_URL api_key database_url Key].each do |name|
      it "matches #{name}" do
        expect(Profiler::Redaction::SECRET_ENV_NAME).to match(name)
      end
    end

    %w[KEYBOARD_LAYOUT MONKEY_PATCH TOKENIZER_MODE DATABASE_URL_POOL PASSWORDLESS RAILS_ENV].each do |name|
      it "does not match #{name}" do
        expect(Profiler::Redaction::SECRET_ENV_NAME).not_to match(name)
      end
    end
  end

  describe "Profiler::Redaction.env_visible?" do
    it "hides a secret name even when env_allowlist is :all or names it" do
      [:all, %w[DATABASE_URL KEY]].each do |allowlist|
        Profiler.configuration.env_allowlist = allowlist
        expect(Profiler::Redaction.env_visible?("DATABASE_URL")).to be(false)
        expect(Profiler::Redaction.env_visible?("KEY")).to be(false)
        expect(Profiler::Redaction.env_visible?("KEYBOARD_LAYOUT")).to be(allowlist == :all)
      end
    end

    it "masks the value in env_snapshot, env_value and env_overrides" do
      Profiler.configuration.env_allowlist = :all
      mask = Profiler::Redaction::MASK

      expect(Profiler::Redaction.env_snapshot("DATABASE_URL" => "postgres://u:p@h/db", "TZ" => "UTC"))
        .to include("DATABASE_URL" => mask, "TZ" => "UTC")
      expect(Profiler::Redaction.env_value("KEY", "abc")).to eq(mask)
      expect(Profiler::Redaction.env_overrides("KEY" => { "value" => "abc", "original" => "def" }))
        .to eq("KEY" => { "value" => mask, "original" => mask })
    end

    it "shows it again when redact_sensitive_data is off" do
      Profiler.configuration.env_allowlist = :all
      Profiler.configuration.redact_sensitive_data = false

      expect(Profiler::Redaction.env_visible?("DATABASE_URL")).to be(true)
    end
  end
end
