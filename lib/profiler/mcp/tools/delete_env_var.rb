# frozen_string_literal: true

require "mcp"
require_relative "../slave_support"
require_relative "../../env_key_policy"
require_relative "../../env_editor"

module Profiler
  module MCP
    module Tools
      class DeleteEnvVar
        def self.call(params)
          key = params["key"].to_s.strip

          return [{ type: "text", text: "Error: key cannot be blank." }] if key.empty?
          # The editor mode and write allow list come first, before the store, ENV or a slave.
          if (message = Profiler::EnvEditor.refusal_message(key))
            return ::MCP::Tool::Response.new([{ type: "text", text: "Error: #{message}." }], error: true)
          end
          # Checked before the store is written, and before a slave is asked: a refused key never
          # reaches the file nor ENV.
          if (reason = Profiler::EnvKeyPolicy.rejection(key))
            return ::MCP::Tool::Response.new(
              [{ type: "text", text: "Error: #{reason}; #{key} was left unchanged." }],
              error: true
            )
          end

          if (proxy = MCP::SlaveSupport.with_slave_proxy(params))
            data = proxy.patch_json("/_profiler/api/env_vars", { key: key, value: "" })
            return ::MCP::Tool::Response.new([{ type: "text", text: "Error: #{data["error"]}" }], error: true) if data["error"]
            return [{ type: "text", text: "Deleted #{key} on slave '#{params["slave"]}'. Override persisted across restarts until reset." }]
          end

          Profiler.env_override_store.delete(key)
          ENV.delete(key)

          [{ type: "text", text: "Deleted #{key}. Override persisted: it will remain deleted across restarts until reset." }]
        rescue Profiler::EnvOverrideStore::Error => e
          ::MCP::Tool::Response.new([{ type: "text", text: "Error: #{e.message}; #{key} was left unchanged." }], error: true)
        end
      end
    end
  end
end
