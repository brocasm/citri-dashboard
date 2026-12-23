#!/usr/bin/env bash
# Launch Citri with the dashboard middleware via rackup + a per-engine .ru file.
#
# Engine choice is just the config file:
#   ENGINE=qwen4 ./run_citri.sh   (default)
#   ENGINE=muse  ./run_citri.sh
# The matching examples/config_<engine>.ru in the dashboard repo is launched
# with rackup.
#
# Engine gem handling (MODE):
#   MODE=production (default): gem install the gem normally (downloads it).
#   MODE=development: build the local git repo and install it locally.
#     BACKEND_DIR points at the backend repo (default ~/citri-project).
set -euo pipefail

# User-installed gems (systemd PATH often omits their bin dir).
PATH="$(ruby -e 'print Gem.user_dir')/bin:$PATH"
export PATH

ENGINE="${ENGINE:-qwen4}"
MODE="${MODE:-production}"
BACKEND_DIR="${BACKEND_DIR:-$HOME/citri-project}"
DASHBOARD_DIR="${DASHBOARD_DIR:-$HOME/citri-project/citri-dashboard}"
HOST="${HOST:-0.0.0.0}"
PORT="${PORT:-8080}"

case "$ENGINE" in
  qwen4) ENGINE_GEM="citri-qwen4-rx7900xtx" ;;
  muse)  ENGINE_GEM="citri-museglimmer15-rx7900xtx" ;;
  *) echo "unknown ENGINE '$ENGINE' (expected qwen4 or muse)" >&2; exit 1 ;;
esac

# Engine gem present? Otherwise install per MODE.
if ! gem list -i "$ENGINE_GEM" >/dev/null 2>&1; then
  case "$MODE" in
    production)
      echo "gem $ENGINE_GEM missing — gem install (production mode)"
      gem install "$ENGINE_GEM" --no-document -q
      ;;
    development)
      REPO_DIR="$BACKEND_DIR/$ENGINE_GEM"
      [[ -d "$REPO_DIR/.git" || -f "$REPO_DIR"/*.gemspec ]] || {
        echo "backend repo not found: $REPO_DIR (set BACKEND_DIR)" >&2; exit 1; }
      echo "gem $ENGINE_GEM missing — building local repo (development mode)"
      ( cd "$REPO_DIR" && gem build *.gemspec --no-cache -q && gem install --local "$ENGINE_GEM"-*.gem --no-document -q )
      ;;
    *) echo "unknown MODE '$MODE' (expected production or development)" >&2; exit 1 ;;
  esac
fi

# Only forward variables that were set — unset ones must keep the .ru defaults.
[[ -n "${CITRI_MODEL:-}" ]] && export CITRI_MODEL
[[ -n "${CITRI_DRAFT:-}" ]] && export CITRI_DRAFT
[[ -n "${CITRI_REASONING:-}" ]] && export CITRI_REASONING
export CITRI_CTX="${CITRI_CTX:-262144}" CITRI_CACHE_MIB="${CITRI_CACHE_MIB:-6144}" \
       CITRI_ALLOWED_HOST="${CITRI_ALLOWED_HOST:-your-ip-or-hostname,your-fqdn}"

# Local-file checks (only for paths that were given).
[[ -z "${CITRI_MODEL:-}" || -f "$CITRI_MODEL" ]] || { echo "model not found: $CITRI_MODEL" >&2; exit 1; }
[[ -z "${CITRI_DRAFT:-}" || "$CITRI_DRAFT" == "false" || -f "$CITRI_DRAFT" ]] || { echo "draft not found: $CITRI_DRAFT" >&2; exit 1; }

CONFIG="$DASHBOARD_DIR/examples/config_${ENGINE}.ru"
[[ -f "$CONFIG" ]] || { echo "config not found: $CONFIG" >&2; exit 1; }

cd "$DASHBOARD_DIR"
echo "launching: rackup -o $HOST -p $PORT examples/config_${ENGINE}.ru (engine=$ENGINE, mode=$MODE)"
exec rackup -o "$HOST" -p "$PORT" "examples/config_${ENGINE}.ru"
