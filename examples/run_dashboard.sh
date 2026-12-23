#!/usr/bin/env bash
# Launch the dashboard process (separate from the engine) via rackup + webrick.
# Serves /monitor*, forwards /metrics + /metrics/stream to the engine-side
# Publisher (CITRI_PUBLISHER_URL), and owns /control/* (Wave 4).
#
# Port: PORT (or CITRI_DASHBOARD_PORT), default 8082.
# The engine keeps 8080; the dashboard never imports citri or holds a Recorder.
set -euo pipefail

# User-installed gems (systemd PATH often omits their bin dir).
PATH="$(ruby -e 'print Gem.user_dir')/bin:$PATH"
export PATH

HOST="${HOST:-0.0.0.0}"
PORT="${PORT:-${CITRI_DASHBOARD_PORT:-8082}}"

echo "launching: rackup -s webrick -o $HOST -p $PORT examples/config_dashboard.ru (publisher=${CITRI_PUBLISHER_URL:-http://127.0.0.1:8080})"
exec rackup -s webrick -o "$HOST" -p "$PORT" examples/config_dashboard.ru