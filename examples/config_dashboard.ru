# frozen_string_literal: true
# Standalone dashboard .ru (kept for manual debugging; the monolith
# `citri-server serve` is the production path and serves the dashboard
# itself on its single port).
#
# publisher_url, allowed_host and the control paths all come from the install
# conf written by `citri-server install`. Nothing is read from the
# environment. No second public port is launched by examples/run_dashboard.sh
# anymore — that script now execs `citri-server serve`.
require 'citri/dashboard'
conf = Citri::Dashboard::Config.load
run Citri::Dashboard::Proxy.new(
  publisher_url: conf['CITRI_PUBLISHER_URL'],
  build_root: File.expand_path('../lib/citri/dashboard/build', __dir__),
  server_socket: conf['CITRI_SERVER_SOCKET'],
  token_file: conf['CITRI_SERVER_TOKEN_FILE'],
  allowed_host: conf['CITRI_ALLOWED_HOST']
)