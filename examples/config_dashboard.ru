# frozen_string_literal: true
# Dashboard config.ru (citri-dashboard.service → run_dashboard.sh).
# Separate process (default 0.0.0.0:8082) serving the static /monitor build,
# forwarding /metrics and /metrics/stream to the engine-side Publisher, and
# owning /control/* (Wave 4). No `require 'citri'`, no engine, no Recorder:
# the dashboard survives engine stop/start.
#
# Environment (see examples/run_dashboard.sh and the README):
#   CITRI_PUBLISHER_URL   (default http://127.0.0.1:8080) — engine metrics endpoint.
#   CITRI_ALLOWED_HOST    — Host authorities accepted beside loopback.
#   CITRI_CONTROL_SOCKET  (default /run/citri-control/control.sock) — Wave 4.
#   CITRI_CONTROL_TOKEN_FILE (default ~/.config/citri-control/token) — Wave 4.
require 'citri/dashboard'
run Citri::Dashboard::Proxy.new(
  publisher_url: ENV.fetch('CITRI_PUBLISHER_URL', 'http://127.0.0.1:8080'),
  build_root: File.expand_path('../lib/citri/dashboard/build', __dir__),
  control_socket: ENV.fetch('CITRI_CONTROL_SOCKET', '/run/citri-control/control.sock'),
  token_file: ENV.fetch('CITRI_CONTROL_TOKEN_FILE', File.expand_path('~/.config/citri-control/token')),
  allowed_host: ENV['CITRI_ALLOWED_HOST']
)