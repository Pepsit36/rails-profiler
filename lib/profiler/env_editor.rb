# frozen_string_literal: true

require_relative "env_key_policy"
require_relative "redaction"

module Profiler
  # Whether the profiler may change an environment variable, asked by the env_vars controller and
  # by the four MCP tools that write (set, delete, reset, reset_all) before they touch the
  # overrides file or ENV. :off also closes every read of ENV values (read_refusal).
  #
  # config.env_editor says whether anything may be written: :off and :read refuse every write.
  # config.env_write_allowlist then narrows the names, with the syntax of config.env_allowlist.
  # Profiler::EnvKeyPolicy comes last and stays as it was.
  module EnvEditor
    MODES = %i[off read write].freeze

    module_function

    # The mode as a Symbol, :off when the setting holds anything else (Configuration refuses it,
    # so this only happens when the instance variable was set around the setter): a guard that
    # cannot read its setting closes instead of opening.
    def mode
      value = Profiler.configuration.env_editor
      MODES.include?(value) ? value : :off
    end

    # Whether the editor is off: no write is accepted and no ENV value is shown or collected.
    def off?
      mode == :off
    end

    # Why ENV is not shown, or nil. :read and :write show the values the masking lets through.
    def read_refusal
      return nil unless off?

      "the environment editor is off (config.env_editor = :off); set config.env_editor = :read " \
        "or :write to show environment variables"
    end

    def write_mode?
      mode == :write
    end

    # Whether the names are limited by config.env_write_allowlist.
    def restricted?
      ![nil, :all].include?(Profiler.configuration.env_write_allowlist)
    end

    # Why a write to key is refused by the mode or the allow list, or nil. The same text serves
    # the API and the MCP tools. EnvKeyPolicy is asked separately.
    def refusal(key)
      return mode_refusal unless write_mode?

      list_refusal(key) unless name_listed?(key)
    end

    # Why every write is refused by the mode, or nil.
    def mode_refusal
      return nil if write_mode?

      "the environment editor is #{mode} (config.env_editor = :#{mode}); set config.env_editor = :write " \
        "to change environment variables"
    end

    def list_refusal(key)
      "#{key} is not in config.env_write_allowlist, so the profiler does not change it"
    end

    # The allow list and the mode only, not EnvKeyPolicy.
    def writable?(key)
      refusal(key).nil?
    end

    # Whether the editor would accept a write to key: mode, allow list, then EnvKeyPolicy.
    def accepts?(key)
      writable?(key) && Profiler::EnvKeyPolicy.allowed?(key)
    end

    # Whether the name passes config.env_write_allowlist (true when there is none).
    def name_listed?(key)
      allowlist = Profiler.configuration.env_write_allowlist
      return true if allowlist.nil?

      Profiler::Redaction.allowlist_matcher(allowlist).call(key.to_s)
    end

    # refusal(key) as the sentence the API and the MCP tools answer with, or nil.
    def refusal_message(key)
      reason = refusal(key)
      reason && "#{reason}; #{key} was left unchanged"
    end

    # The sentence for a write that is not about one variable (reset_all), or nil.
    def mode_refusal_message
      reason = mode_refusal
      reason && "#{reason}; nothing was changed"
    end

    # Resets the overrides this editor may reset and returns { reset: [names], skipped: [names] }.
    # With no config.env_write_allowlist this is EnvOverrideStore#reset_all, unchanged. With one,
    # only the listed variables go back to their original value, the others keep their override
    # and are returned in skipped: refusing the whole reset would leave no way to undo the edits
    # the list allows, and resetting variables the list forbids to write would go around it.
    def reset_all(store)
      unless restricted?
        names = active_override_names(store)
        store.reset_all
        return { reset: names, skipped: [] }
      end

      reset, skipped = active_override_names(store).partition { |name| name_listed?(name) }
      reset.each { |name| store.reset(name) }
      { reset: reset, skipped: skipped }
    end

    # Overrides that are in force: an entry already reset waits in the file to expire and is not one.
    def active_override_names(store)
      store.all_overrides.reject { |_name, entry| entry.is_a?(Hash) && entry["value"] == EnvOverrideStore::RESTORE_SENTINEL }.keys
    end

    # The keys, among keys, a write would be accepted for.
    def writable_keys(keys)
      write_mode? ? keys.select { |key| accepts?(key) } : []
    end
  end
end
