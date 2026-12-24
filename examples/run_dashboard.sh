#!/usr/bin/env bash
# Compatibility wrapper (Phase 5): the dashboard is no longer a separate
# process. Everything (monitor, metrics proxy, control, engines) is served by
# the unified monolith on its single port — this script just execs it, so old
# units/aliases keep working. No second public port.
#
# Configuration comes from ~/.config/citri-control/install.conf (written by
# `citri-control install`); the monolith reads the same file.
set -euo pipefail

# User-installed gems (systemd PATH often omits their bin dir).
PATH="$(ruby -e 'print Gem.user_dir')/bin:$PATH"
export PATH

CONF="$HOME/.config/citri-control/install.conf"
[[ -r "$CONF" ]] || { echo "missing $CONF - run: citri-control install --allowed-host <hosts>" >&2; exit 1; }

source "$CONF"
exec citri-control serve --conf "$CONF"
