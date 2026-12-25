# frozen_string_literal: true

require_relative 'test_helper'

# HF21: the mock engine (examples/mock_engine.rb) answers the three routes the
# router relays, so the whole serve flow validates without a GPU or a real
# engine. Pure rack (stdlib Net::HTTP only) — one app, driven directly here.
class MockEngineTest < Minitest::Test
  MODELS = %w[Qwen4/RX7900XTX MuseGlimmer15/RX7900XTX].freeze

  def setup
    # .ru is not a require-able extension (require appends .rb); load it.
    load File.expand_path('../examples/config_mock.ru', __dir__)
    @app = MockEngine::APP
  end

  def call(path, method: 'GET', body: nil, content_type: nil)
    env = {
      'REQUEST_METHOD' => method, 'PATH_INFO' => path, 'rack.input' => StringIO.new(body.to_s),
      'HTTP_HOST' => '127.0.0.1'
    }
    env['CONTENT_TYPE'] = content_type if content_type
    status, _headers, body = @app.call(env)
    [status, JSON.parse(body.first.to_s)]
  end

  def test_models_route_lists_mock_models
    status, payload = call('/v1/models')
    assert_equal 200, status
    assert_equal 'list', payload['object']
    assert_equal MODELS, payload['data'].map { |entry| entry['id'] }
  end

  def test_chat_completions_returns_openai_shape
    status, payload = call('/v1/chat/completions', method: 'POST',
                           body: JSON.generate(model: MODELS.first, messages: [{ role: 'user', content: 'hi' }]),
                           content_type: 'application/json')
    assert_equal 200, status
    assert_equal 'chat.completion', payload['object']
    assert_equal MODELS.first, payload['model']
    assert_equal 'hello', payload['choices'].first['message']['content']
    refute_nil payload['usage']['completion_tokens']
  end

  def test_chat_completions_requires_json_object
    status, _payload = call('/v1/chat/completions', method: 'POST', body: 'nope')
    assert_equal 400, status
  end

  def test_metrics_route_reports_a_minimal_entry
    status, payload = call('/metrics')
    assert_equal 200, status
    assert payload.key?('engine')
    assert payload.key?('live')
  end

  def test_unknown_path_is_404
    status, _payload = call('/v1/nope')
    assert_equal 404, status
  end
end