# frozen_string_literal: true

require "mcp"
require_relative "../slave_support"
require_relative "../../env_editor"

module Profiler
  module MCP
    module Tools
      class ResetAllEnvVars
        def self.call(params)
          if (message = Profiler::EnvEditor.mode_refusal_message)
            return ::MCP::Tool::Response.new([{ type: "text", text: "Error: #{message}." }], error: true)
          end

          if (proxy = MCP::SlaveSupport.with_slave_proxy(params))
            data = proxy.delete_json("/_profiler/api/env_vars/reset_all")
            return ::MCP::Tool::Response.new([{ type: "text", text: "Error: #{data["error"]}" }], error: true) if data["error"]
            return [{ type: "text", text: "Reset all ENV overrides on slave '#{params["slave"]}'." }]
          end

          overrides = Profiler.env_override_store.all_overrides
          count = overrides.size

          if count.zero?
            return [{ type: "text", text: "No active overrides to reset." }]
          end

          outcome = Profiler::EnvEditor.reset_all(Profiler.env_override_store)
          return [{ type: "text", text: "Reset #{count} environment variable#{"s" if count != 1} to original values." }] if outcome[:skipped].empty?

          reset = outcome[:reset].size
          [{ type: "text", text: "Reset #{reset} environment variable#{"s" if reset != 1} to original values. " \
                                 "Left as they were, because config.env_write_allowlist does not list them: " \
                                 "#{outcome[:skipped].join(", ")}." }]
        rescue Profiler::EnvOverrideStore::Error => e
          ::MCP::Tool::Response.new([{ type: "text", text: "Error: #{e.message}; nothing was changed." }], error: true)
        end
      end
    end
  end
end
