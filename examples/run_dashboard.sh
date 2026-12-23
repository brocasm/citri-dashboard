#!/usr/bin/env bash
# Launch the dashboard process (separate from the engine) via rackup + webrick.
# Serves /monitor*, forwards /metrics + /metrics/stream to the engine-side
# Publisher, and owns /control/*. The dashboard never imports citri or holds
# a Recorder: it survives engine stop/start.
#
# DIR derives from BASH_SOURCE (this checkout's root). Configuration comes
# from ~/.config/citri-control/install.conf (written by
# `sudo citri-control install`); publisher_url, control paths and
# allowed_host are read from it by examples/config_dashboard.ru. Nothing is
# forwarded from the environment.
set -euo pipefail

# User-installed gems (systemd PATH often omits their bin dir).
PATH="$(ruby -e 'print Gem.user_dir')/bin:$PATH"
export PATH

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

CONF="$HOME/.config/citri-control/install.conf"
[[ -r "$CONF" ]] || { echo "missing $CONF - run: sudo citri-control install --allowed-host <hosts>" >&2; exit 1; }

source "$CONF"
[[ "${CITRI_DIR:-}" == "$DIR" ]] || {
  echo "install.conf CITRI_DIR=$CITRI_DIR but this checkout is $DIR - re-run citri-control install" >&2
  exit 1
}

exec rackup -s webrick -o 0.0.0.0 -p 8082 "$DIR/examples/config_dashboard.ru"