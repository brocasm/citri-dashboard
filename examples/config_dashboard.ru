# frozen_string_literal: true
# Dashboard config.ru (citri-dashboard.service → run_dashboard.sh).
# Separate process (0.0.0.0:8082) serving the static /monitor build,
# forwarding /metrics and /metrics/stream to the engine-side Publisher, and
# owning /control/*. No `require 'citri'`, no engine, no Recorder: the
# dashboard survives engine stop/start.
#
# publisher_url, control socket, token path and allowed_host all come from the
# install conf written by `sudo citri-control install`. Nothing is read from
# the environment.
require 'citri/dashboard'
conf = Citri::Dashboard::Config.load
run Citri::Dashboard::Proxy.new(
  publisher_url: conf['CITRI_PUBLISHER_URL'],
  build_root: File.expand_path('../lib/citri/dashboard/build', __dir__),
  control_socket: conf['CITRI_CONTROL_SOCKET'],
  token_file: conf['CITRI_CONTROL_TOKEN_FILE'],
  allowed_host: conf['CITRI_ALLOWED_HOST']
)