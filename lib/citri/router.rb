# frozen_string_literal: true

require 'json'
require_relative 'router/catalog'
require_relative 'router/ports'
require_relative 'router/supervisor'
require_relative 'router/forwarder'
require_relative 'router/session'

module Citri
  module Router
    # Unified router (Phase 5, W2-T2/T3): one Rack app on the public port.
    # Named Server because Citri::Router is already a module (catalog/ports/
    # supervisor live inside it). Dispatch order: HostGuard -> Session
    # (login/logout + cookie-or-Bearer on every route; nil hook allows all) ->
    # /monitor* (delegate, unmodified PATH_INFO) -> /dashboard* (302 /monitor) ->
    # /control/* -> /metrics* (relay to the active engine port) -> /v1/* -> 404.
    # ponytail: /control/* delegates to the dashboard app until W2-T4 wires the
    # SupervisorRunner adapter (already planned there).
    class Server
      include Citri::Dashboard::RackSupport::HostGuard

      JSON_CONTENT_TYPE = /\Aapplication\/json\b/
      # Action body limit, same as the dashboard proxy (02-PLAN §3.5).
      MAX_ACTION_BODY = 1024

      def initialize(catalog:, supervisor:, dashboard:, forwarder: nil, control: nil,
                     allowed_host: nil, busy_strict: false, session: nil,
                     engine_host: '127.0.0.1')
        init_allowed_hosts(allowed_host)
        @catalog = catalog
        @supervisor = supervisor
        @dashboard = dashboard
        @forwarder = forwarder || Forwarder.new
        # W2-T4: /control/* is served by this injected handler (daemon bridge /
        # SupervisorRunner in production), never delegated to the dashboard app.
        @control = control
        @busy_strict = busy_strict
        # nil -> permissive allow-all hook (tests, T2 contract). Production
        # wiring passes a Session built from the conf (05-PLAN W2-T3); the token
        # is never read from ENV inside lib/ (Phase 4 no-env gate).
        @session = session || ->(_env) { nil }
        @engine_host = engine_host
      end

      def call(env)
        return host_guarded unless local_authority?(env['HTTP_HOST'])
        path = env['PATH_INFO'].to_s
        # Session owns /dashboard/login|logout and the deny responses; its hook
        # returns nil when the route is allowed (or auth is disabled), an Array
        # response when denied. A falsy hook return (false) is the legacy
        # T2 deny contract: it falls through to the pinned 401.
        denied = @session.call(env)
        return denied if denied.is_a?(Array)
        return unauthorized unless denied.nil?
        return not_implemented if path == '/dashboard/login' || path == '/dashboard/logout'
        return @dashboard.call(env) if monitor_path?(path)
        return [302, { 'location' => '/monitor' }, []] if path == '/dashboard' || path == '/dashboard/'
        return relay_metrics(env, path) if path == '/metrics' || path == '/metrics/stream'
        return models_json if path == '/v1/models'
        return completions(env) if path == '/v1/chat/completions'
        return control_route(env, path) if path == '/control/status' || path == '/control/action'
        not_found
      end

      private

      def monitor_path?(path)
        path == '/monitor' || path == '/monitor/' || path.start_with?('/monitor/')
      end

      def host_guarded
        [400, { 'content-type' => 'text/plain' },
         ["citri-server: requests to this endpoint are only served on a loopback Host (e.g. \"http://127.0.0.1\" or \"http://localhost\")\n"]]
      end

      def unauthorized
        json(401, { error: 'unauthorized', code: 'unauthorized' })
      end

      def not_implemented
        json(501, { error: 'not implemented' })
      end

      def unsupported_media_type
        json(415, { error: 'unsupported media type', code: 'unsupported_media_type' })
      end

      # /control/* (W2-T4): answered by the injected control handler — no more
      # delegation to the dashboard app. CSRF rule (P5-D7): /control/action is
      # same-origin fetch only — a JSON content type; anything else is refused.
      def control_route(env, path)
        if path == '/control/action' && !JSON_CONTENT_TYPE.match?(env['CONTENT_TYPE'].to_s)
          return unsupported_media_type
        end
        return json(503, { error: 'control unavailable' }) if @control.nil?

        if path == '/control/status'
          return [405, { 'content-type' => 'text/plain', 'allow' => 'GET, HEAD' }, ["Method Not Allowed\n"]] unless
            %w[GET HEAD].include?(env['REQUEST_METHOD'].to_s)

          reply = @control.call('status', nil, nil)
        else # /control/action
          return [405, { 'content-type' => 'text/plain', 'allow' => 'POST' }, ["Method Not Allowed\n"]] unless
            env['REQUEST_METHOD'].to_s == 'POST'

          body = read_body(env['rack.input'])
          return json(413, { error: 'body too large' }) if body.bytesize > MAX_ACTION_BODY
          parsed = begin
            JSON.parse(body)
          rescue JSON::ParserError
            nil
          end
          # The handler decides action validity (it answers invalid_action with
          # its own code); the router only forwards a parsed JSON object.
          return json(400, { error: 'body must be a JSON object' }) unless parsed.is_a?(Hash)
          reply = @control.call(parsed['action'], parsed['backend'], parsed['confirm'])
        end
        control_reply(reply)
      end

      # Daemon reply -> HTTP status (02-PLAN §3.5 mapping, kept by W2-T4).
      # Handlers may reply with symbol or string keys; normalize once here.
      def control_reply(reply)
        reply = reply.transform_keys(&:to_s) if reply.is_a?(Hash)
        return json(200, reply) if reply.is_a?(Hash) && reply['ok'] == true

        code = reply.is_a?(Hash) ? reply['code'].to_s : ''
        status = if code.start_with?('invalid_') then 400
                 elsif code == 'busy' then 409
                 elsif code == 'timeout' then 504
                 else 502
                 end
        json(status, reply.is_a?(Hash) ? reply.merge('error' => code) : { error: 'action failed' })
      end

      def not_found
        json(404, { error: 'not found' })
      end

      def json(status, payload)
        [status,
         { 'content-type' => 'application/json; charset=utf-8',
           'cache-control' => 'no-store',
           'x-content-type-options' => 'nosniff' },
         [JSON.generate(payload)]]
      end

      # Union of every catalog's MODELS, no engine loaded (P5 must-haves).
      def models_json
        ids = @catalog.values.flat_map { |entry| entry[:models] || [] }.uniq
        json(200, { object: 'list', data: ids.map { |id| { id: id } } })
      end

      # One read of the request body, then routing (P5-D8):
      # strict busy -> 409; known model with its engine mounted -> that engine;
      # else the mounted engine serves it (fallback, warn); nothing mounted ->
      # 503 model_not_loaded. Auto-switch loads the requested engine: W3.
      def completions(env)
        body = read_body(env['rack.input'])
        model = model_of(body)
        mounted = @supervisor.mounted # [name, entry] or nil
        _name, entry = mounted if mounted

        if entry && entry[:state] == 'ready' && @busy_strict && !model.nil? &&
           !(entry[:models] || []).include?(model)
          return json(409, { error: 'busy', code: 'busy' })
        end

        return json(503, { error: 'model_not_loaded', code: 'model_not_loaded' }) unless entry && entry[:port]

        backend = backend_for(model)
        target = backend && @supervisor.status(backend)
        if target && target[:state] == 'ready' && target[:port]
          return forward_to(target[:port], body, env)
        end

        warn("citri-server: model #{model.inspect} not routed; served by mounted engine") unless
          model.nil? || (entry[:models] || []).include?(model)
        forward_to(entry[:port], body, env)
      end

      # Catalog backend holding `model`, or nil when unknown.
      def backend_for(model)
        return nil if model.nil?
        @catalog.find { |_name, entry| (entry[:models] || []).include?(model) }&.first
      end

      def model_of(body)
        parsed = JSON.parse(body) rescue nil
        parsed.is_a?(Hash) ? parsed['model'] : nil
      end

      def forward_to(port, body, env)
        headers = {}
        value = env['CONTENT_TYPE'].to_s
        headers['content-type'] = value unless value.empty?
        @forwarder.forward(port, '/v1/chat/completions', method: 'POST',
                           headers: headers, body: body)
      end

      def relay_metrics(env, path)
        unless %w[GET HEAD].include?(env['REQUEST_METHOD'].to_s)
          return [405, { 'content-type' => 'text/plain', 'allow' => 'GET, HEAD' }, ["Method Not Allowed\n"]]
        end
        mounted = @supervisor.mounted
        return json(503, { error: 'engine unavailable' }) unless mounted

        _name, entry = mounted
        return json(503, { error: 'engine unavailable' }) unless entry[:port]

        upstream = path
        query = env['QUERY_STRING'].to_s
        upstream += "?#{query}" unless query.empty?
        @forwarder.forward(entry[:port], upstream, method: env['REQUEST_METHOD'],
                           stream: path == '/metrics/stream', host: @engine_host)
      end

      def read_body(input)
        input.respond_to?(:read) ? input.read.to_s : ''
      end
    end
  end
end
