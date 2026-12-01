# frozen_string_literal: true

require "mcp"
require_relative "../slave_support"
require_relative "../../env_editor"

require "uri"

module Profiler
  module MCP
    module Tools
      class ResetEnvVar
        def self.call(params)
          key = params["key"].to_s.strip

          return [{ type: "text", text: "Error: key cannot be blank." }] if key.empty?
          if (message = Profiler::EnvEditor.refusal_message(key))
            return ::MCP::Tool::Response.new([{ type: "text", text: "Error: #{message}." }], error: true)
          end

          if (proxy = MCP::SlaveSupport.with_slave_proxy(params))
            data = proxy.delete_json("/_profiler/api/env_vars/reset?key=#{URI.encode_www_form_component(key)}")
            return ::MCP::Tool::Response.new([{ type: "text", text: "Error: #{data["error"]}" }], error: true) if data["error"]
            return [{ type: "text", text: "Reset #{key} on slave '#{params["slave"]}'." }]
          end

          overrides = Profiler.env_override_store.all_overrides
          unless overrides.key?(key)
            return [{ type: "text", text: "No active override for #{key}." }]
          end

          restored = Profiler.env_override_store.reset(key)

          done = restored ? "original value restored" : "ENV left unchanged"
          [{ type: "text", text: "Reset #{key}: override removed, #{done} in this process." }]
        rescue Profiler::EnvOverrideStore::Error => e
          ::MCP::Tool::Response.new([{ type: "text", text: "Error: #{e.message}; #{key} was left unchanged." }], error: true)
        end
      end
    end
  end
end
