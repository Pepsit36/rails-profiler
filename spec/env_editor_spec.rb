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

  describe ".mode" do
    it "fails closed: an invalid value forced past the setter gives :off, never :write" do
      Profiler.configuration.instance_variable_set(:@env_editor, :bogus)
      expect(described_class.mode).to eq(:off)
      expect(described_class).to be_off
      expect(described_class).not_to be_writable("ANYTHING")
      expect(described_class.read_refusal).to include("config.env_editor")
    end

    it "fails closed on nil" do
      Profiler.configuration.instance_variable_set(:@env_editor, nil)
      expect(described_class.mode).to eq(:off)
    end

    it "answers :write only when the setting is :write" do
      expect(described_class.read_refusal).to be_nil
      Profiler.configuration.env_editor = :read
      expect(described_class.read_refusal).to be_nil
      Profiler.configuration.env_editor = :off
      expect(described_class.read_refusal).to include("config.env_editor = :off")
    end
  end

  describe "config.env_write_allowlist" do
    it "defaults to nil" do
      expect(Profiler.configuration.env_write_allowlist).to be_nil
    end

    it "accepts nil, :all, and an Array of Strings, Symbols and Regexps" do
      [nil, :all, [], %w[A B], [:A, /\AFEATURE_/], ["A", :B, /C/]].each do |value|
        Profiler.configuration.env_write_allowlist = value
        expect(Profiler.configuration.env_write_allowlist).to eq(value)
      end
    end

    [1, { "A" => 1 }, [1], [nil], "A", :other, [["A"]]].each do |value|
      it "refuses #{value.inspect} and says what is permitted" do
        Profiler.configuration.env_write_allowlist = %w[KEEP]
        expect { Profiler.configuration.env_write_allowlist = value }
          .to raise_error(ArgumentError, /config\.env_write_allowlist must be nil, :all, or an Array of Strings, Symbols and Regexps/)
        expect(Profiler.configuration.env_write_allowlist).to eq(%w[KEEP])
      end
    end

    it "does not count :all as a restriction" do
      Profiler.configuration.env_write_allowlist = :all
      expect(described_class).not_to be_restricted
      Profiler.configuration.env_write_allowlist = []
      expect(described_class).to be_restricted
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

  describe "Profiler::Redaction.env_visible?" do
    before { Profiler.configuration.env_allowlist = :all }

    # What the existing filter (DEFAULT_FILTER_PARAMETERS, substring and case-insensitive) does
    # with a name, including the false positive and the gaps documented in docs/security.md.
    %w[APIKEY API_KEY SECRET SECRET_KEY_BASE GITHUB_TOKEN DB_PASSWORD DB_PASSWD DATABASE_URL
       DATABASE_URL_REPLICA REPLICA_DATABASE_URL database_url TOKENIZER_MODE].each do |name|
      it "masks #{name} even with env_allowlist = :all" do
        expect(Profiler::Redaction.env_visible?(name)).to be(false)
      end
    end

    # KEY and STRIPEKEY: a :key entry would also mask keyword and KEYBOARD_LAYOUT.
    %w[KEY STRIPEKEY KEYBOARD_LAYOUT MONKEY_PATCH RAILS_ENV].each do |name|
      it "shows #{name} when env_allowlist is :all" do
        expect(Profiler::Redaction.env_visible?(name)).to be(true)
      end
    end

    it "hides a secret name that env_allowlist names" do
      Profiler.configuration.env_allowlist = %w[DATABASE_URL]
      expect(Profiler::Redaction.env_visible?("DATABASE_URL")).to be(false)
    end

    it "masks the value in env_snapshot, env_value and env_overrides" do
      Profiler.configuration.env_allowlist = :all
      mask = Profiler::Redaction::MASK

      expect(Profiler::Redaction.env_snapshot("DATABASE_URL" => "postgres://u:p@h/db", "TZ" => "UTC"))
        .to include("DATABASE_URL" => mask, "TZ" => "UTC")
      expect(Profiler::Redaction.env_value("API_KEY", "abc")).to eq(mask)
      expect(Profiler::Redaction.env_overrides("API_KEY" => { "value" => "abc", "original" => "def" }))
        .to eq("API_KEY" => { "value" => mask, "original" => mask })
    end

    it "shows it again when redact_sensitive_data is off" do
      Profiler.configuration.env_allowlist = :all
      Profiler.configuration.redact_sensitive_data = false

      expect(Profiler::Redaction.env_visible?("DATABASE_URL")).to be(true)
    end
  end
end
