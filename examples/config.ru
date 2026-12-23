# frozen_string_literal: true

# Example config.ru for citri-dashboard.
#
# The maintainer's illustrative snippet for the (abandoned) core-side metrics
# used `require 'citri/metrics'` and `Citri::Metrics::Middleware`. This gem is
# named `citri-dashboard`, so the canonical mapping is:
#
#   require 'citri/dashboard'          ->  Citri::Dashboard::Middleware
#
# There is no `Citri::Metrics` alias; that name belongs to the abandoned
# core-side work. Attach the middleware in front of Citri::Server.app and pass
# the engine; everything outside /metrics, /metrics/stream and /monitor* is
# passed through untouched.

require 'citri'
require 'citri/dashboard'

engine = Citri::Engine.new # adjust to your engine setup (citri >= 0.1.4)

use Citri::Dashboard::Middleware, engine
# Default: loopback Host only. To also serve over a private VPN IP or hostname
# (Netbird), pin a comma-separated list of exact authorities instead of
# weakening the check — each entry an IP literal or an exact DNS FQDN
# (no wildcards, ports, CIDR or schemes):
#   use Citri::Dashboard::Middleware, engine,
#       allowed_host: '100.144.33.185,cachyos-ia.netbird.grevire'
run Citri::Server.app(engine, host: '127.0.0.1')