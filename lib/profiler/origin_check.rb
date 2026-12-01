# frozen_string_literal: true

require "uri"

module Profiler
  # The Origin rule shared by the MCP transport (Profiler::MCP::HttpGuard) and the controllers'
  # writes (Profiler::ApplicationController): a request that carries an Origin has to come from
  # the profiler's own origin, or from one listed by name in cors_allowed_origins. A request
  # without an Origin (curl, a script, a server) is not concerned.
  #
  # The wildcard "*" never matches here: it opens CORS reads, not a write, and the Origin "null"
  # (a sandboxed frame, a file page) is always refused.
  #
  # With extensions: true, the browser extension schemes also pass, as in the default
  # frame_ancestors: the DevTools panel writes (replay, clear) from a chrome-extension:// or
  # moz-extension:// page. The scheme is compared exactly, in lowercase, against a bare origin.
  module OriginCheck
    EXTENSION_ORIGIN = %r{\A(?:chrome|moz)-extension://[^/@\s]+\z}

    class << self
      # Returns nil when the request may proceed, otherwise a sentence naming the Origin.
      def denial(request, config = Profiler.configuration, extensions: false)
        origin = request.get_header("HTTP_ORIGIN")
        return nil if origin.nil? || origin.empty? || allowed?(origin, request, config, extensions: extensions)

        "Cross-origin request refused: Origin #{origin} is not allowed"
      end

      def allowed?(origin, request, config = Profiler.configuration, extensions: false)
        return false if origin == "null"
        return true if Array(config.cors_allowed_origins).include?(origin) && origin != "*"
        return true if extensions && EXTENSION_ORIGIN.match?(origin)

        same_origin?(origin, request)
      end

      # The Origin's host and port against the Host header: the scheme is left out, since behind
      # a proxy that ends TLS the request says http while the browser's Origin says https, and the
      # default port of the Origin's scheme is dropped. Only scheme, host and port count: an Origin
      # that carries a path, a query, a fragment or user information is not a browser's, refused.
      def same_origin?(origin, request)
        uri = URI.parse(origin)
        host = request.get_header("HTTP_HOST").to_s.downcase
        return false if uri.host.nil? || host.empty?
        return false if uri.userinfo || !uri.path.to_s.empty? || uri.query || uri.fragment

        authority = uri.port == uri.default_port ? uri.host.downcase : "#{uri.host.downcase}:#{uri.port}"
        host = host.delete_suffix(":#{uri.default_port}")
        authority == host
      rescue URI::InvalidURIError
        false
      end
    end
  end
end
