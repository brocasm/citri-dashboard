# frozen_string_literal: true

# Mock OpenAI engine (HF21): answers the three routes the router relays --
# /v1/models, /v1/chat/completions, /metrics -- so the full serve flow
# validates without a GPU or a real engine. Pure rack + stdlib: no new gem.
# ASCII-only on purpose: distro rubies (fedora dnf, ubuntu apt) default to
# US-ASCII with no LANG in containers -- a UTF-8 char here would crash the
# spawned rackup child (invalid byte sequence in US-ASCII).
#
# Manual use (one backend, one port):
#   rackup -o 127.0.0.1 -p 9090 examples/config_mock.ru
# Catalog use: `citri-control install ... --autoup mock` seeds this file into
# the config dir (examples/config_*.ru are copied) and the supervisor spawns
# it as the `mock` backend. The daemon's control allowlist is qwen4/muse only,
# so the mock is started through autoup, never /control/action.
#
# MODELS must mirror the models this backend serves. It is a single-line
# quoted assignment: Citri::Router::Catalog scans it read-only (no eval), so
# this file doubles as the backend's config_*.ru when copied to the config dir.
MODELS = ['Qwen4/RX7900XTX', 'MuseGlimmer15/RX7900XTX']

require 'json'

module MockEngine
  APP = lambda do |env|
    path = env['PATH_INFO'].to_s
    case path
    when '/v1/models'
      json(200, object: 'list', data: MODELS.map { |id| { id: id, object: 'model' } })
    when '/v1/chat/completions'
      return json(400, error: 'mock: body must be a JSON object') unless
        (body = env['rack.input'].read.to_s) && (parsed = begin
          JSON.parse(body)
        rescue JSON::ParserError
          nil
        end).is_a?(Hash)
      json(200, object: 'chat.completion', model: parsed['model'],
                choices: [{ index: 0, message: { role: 'assistant', content: 'hello' }, finish_reason: 'stop' }],
                usage: { prompt_tokens: 0, completion_tokens: 1, total_tokens: 1 })
    when '/metrics'
      json(200, engine: { model: MODELS.first, mock: true },
                live: { state: 'idle', busy: false }, requests: 1)
    else
      json(404, error: 'not found')
    end
  end

  def self.json(status, payload)
    [status, { 'content-type' => 'application/json; charset=utf-8' }, [JSON.generate(payload)]]
  end
  private_class_method :json
end

# The `run` DSL exists only under rackup (Rack::Builder); requiring this file
# from a test keeps the module only.
run MockEngine::APP if respond_to?(:run)