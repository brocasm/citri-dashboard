#!/usr/bin/env bash
# Launch the citri control daemon. Used by the citri-control.service unit
# (ExecStart=/usr/bin/bash <dir>/examples/run_control.sh).
set -euo pipefail

# User-installed gems (systemd PATH often omits their bin dir).
PATH="$(ruby -e 'print Gem.user_dir')/bin:$PATH"
export PATH

exec citri-control serve