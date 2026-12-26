# frozen_string_literal: true

require 'json'
require 'openssl'
require 'rack'
require 'time'
require_relative '../dashboard/rack_support'

module Citri
  module Router
    # Session auth (Phase 5, W2-T3, PO decision P5-D7): the Bearer token is
    # required on every route; after /dashboard/login the browser gets a cookie
    # so EventSource and same-origin fetch keep working with no frontend change.
    # ponytail: stateless HMAC cookie — no server-side session store, no
    # revocation before the token rotates (rotation invalidates every cookie,
    # since the value is derived from the token). Upgrade path: exp-carrying
    # signed token + revocation list if per-session control is ever needed.
    class Session
      include Citri::Dashboard::RackSupport::HostGuard
      include Citri::Dashboard::RackSupport::StaticBuild

      SESSION_COOKIE = 'citri_session'
      MAX_AGE = 86_400
      HMAC_KEY = 'citri-session-v1'

      # HF13: build_root is the committed frontend build; when it ships
      # build/login.html (adapter-static prunes route dirs without index.html),
      # GET /dashboard/login serves that page. Default
      # keeps production behavior; tests inject a temp dir.
      def initialize(token:, clock:, build_root: Citri::Dashboard::RackSupport::StaticBuild::DEFAULT_BUILD_ROOT)
        init_allowed_hosts(nil)
        @token = token.to_s
        @clock = clock
        @warned = false
        init_static_build(build_root)
      end

      def self.cookie_value(token)
        OpenSSL::HMAC.hexdigest('SHA256', token.to_s, HMAC_KEY)
      end

      # Rack hook used by Router::Server: nil = let the server continue,
      # Array = full response (login/logout, or the denial).
      def call(env)
        if @token.empty?
          warn_once
          return nil # every route passes
        end
        path = env['PATH_INFO'].to_s
        return login_response(env) if path == '/dashboard/login'
        return logout_response if path == '/dashboard/logout'
        allowed = path.start_with?('/v1/') ? api_allowed?(env) : dashboard_allowed?(env)
        allowed ? nil : deny(env)
      end

      # Dashboard surface (monitor, dashboard, control, metrics): cookie or Bearer.
      def dashboard_allowed?(env)
        bearer_ok?(env) || cookie_ok?(env)
      end

      # API surface (/v1/*): Bearer, loopback peer exempt (HostGuard-style peer check).
      def api_allowed?(env)
        bearer_ok?(env) || (env['REMOTE_ADDR'] && loopback?(env['REMOTE_ADDR']))
      end

      private

      def warn_once
        return if @warned
        @warned = true
        warn('citri-server: CITRI_API_KEY is empty; every route is allowed')
      end

      def bearer_of(env)
        match = /\ABearer\s+(\S+)\z/i.match(env['HTTP_AUTHORIZATION'].to_s)
        match && match[1]
      end

      def bearer_ok?(env)
        secure_equal?(bearer_of(env), @token)
      end

      def cookie_ok?(env)
        value = Rack::Request.new(env).cookies[SESSION_COOKIE]
        secure_equal?(value, self.class.cookie_value(@token))
      end

      # fixed_length_secure_compare raises on length mismatch: guard first.
      def secure_equal?(given, expected)
        given = given.to_s
        expected = expected.to_s
        !given.empty? && given.bytesize == expected.bytesize &&
          OpenSSL.fixed_length_secure_compare(given, expected)
      end

      def login_response(env)
        unless env['REQUEST_METHOD'] == 'POST'
          return login_page(env) if login_page_available?
          return [200, { 'content-type' => 'text/html; charset=utf-8',
                         'cache-control' => 'no-store' }, [login_form]]
        end
        submitted = bearer_of(env) || Rack::Request.new(env).POST['token']
        unless secure_equal?(submitted, @token)
          return unauthorized_json
        end
        [302, { 'location' => '/monitor', 'set-cookie' => session_cookie }, []]
      end

      def logout_response
        cookie = "#{SESSION_COOKIE}=; Path=/; HttpOnly; SameSite=Strict; Max-Age=0"
        [302, { 'location' => '/dashboard/login', 'set-cookie' => cookie }, []]
      end

      def session_cookie
        expires = Time.at(@clock.call + MAX_AGE).httpdate
        "#{SESSION_COOKIE}=#{self.class.cookie_value(@token)}; Path=/; HttpOnly;" \
          " SameSite=Strict; Max-Age=#{MAX_AGE}; Expires=#{expires}"
      end

      # HTML browsers get the login form; anything else the pinned JSON shape.
      def deny(env)
        return unauthorized_json unless env['HTTP_ACCEPT'].to_s.include?('text/html')
        [302, { 'location' => '/dashboard/login' }, []]
      end

      def unauthorized_json
        [401, { 'content-type' => 'application/json; charset=utf-8',
                'cache-control' => 'no-store',
                'x-content-type-options' => 'nosniff' },
         [JSON.generate(error: 'unauthorized', code: 'unauthorized')]]
      end

      # Tiny inline form: no JS, no asset, nothing interpolated (no value to escape).
      # Served only when the committed build has no login page (HF13 fallback).
      def login_form
        <<~HTML
          <!doctype html>
          <html><head><meta charset="utf-8"><title>citri login</title></head>
          <body>
            <form method="post">
              <input type="password" name="token">
              <button type="submit">Sign in</button>
            </form>
          </body></html>
        HTML
      end

      # HF13: the static build's login page when present, inline form otherwise.
      def login_page_available?
        File.file?(File.join(@build_root.to_s, 'login.html'))
      end

      def login_page(env)
        target = '/login.html'
        status, headers, body = @files.call(env.merge('PATH_INFO' => target))
        headers = headers.dup
        headers['cache-control'] = 'no-store' # login is per-attempt, never cached
        headers['x-content-type-options'] = 'nosniff'
        mime = headers['content-type'].to_s
        headers['content-type'] = mime.start_with?('text/html') && !mime.include?('charset') ?
          "#{mime}; charset=utf-8" : mime
        [status, headers, body]
      end
    end
  end
end
