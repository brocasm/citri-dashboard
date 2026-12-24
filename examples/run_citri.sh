#!/usr/bin/env bash
# Manual single-engine debug launcher. In production the engine runs are
# INTERNAL to the router (Supervisor, started by `citri-control serve` or
# CITRI_AUTOUP_BACKENDS) — this script is kept only for running one engine by
# hand outside the monolith (rackup + the per-engine .ru file).
#
# Usage: run_citri.sh <qwen4|muse> <production|development>
#
# What this script derives (nothing from the environment):
#   DIR         = this checkout's root (from BASH_SOURCE)
#   BACKEND_DIR = parent directory, where engine repos live in development mode
# Configuration comes from one file: ~/.config/citri-control/install.conf
# (written by `citri-control install`). Engine parameters (model, draft,
# mmproj, ctx, reasoning, cache, mode) are literals in the matching
# examples/config_<engine>.ru — edit the .ru, not this script.
set -euo pipefail

# User-installed gems (systemd PATH often omits their bin dir).
PATH="$(ruby -e 'print Gem.user_dir')/bin:$PATH"
export PATH

# 1. Argv validation: engine + mode both required.
ENGINE="${1:-}"
MODE="${2:-}"
case "$ENGINE" in qwen4|muse) ;; *)
  echo "usage: run_citri.sh <qwen4|muse> <production|development>" >&2; exit 2 ;;
esac
case "$MODE" in production|development) ;; *)
  echo "usage: run_citri.sh <qwen4|muse> <production|development>" >&2; exit 2 ;;
esac

# 2. Derive this checkout's root from the script's own location.
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BACKEND_DIR="$(dirname "$DIR")"

# 3. Conf preflight: missing conf fails loudly with the remedy.
CONF="$HOME/.config/citri-control/install.conf"
[[ -r "$CONF" ]] || { echo "missing $CONF - run: citri-control install --allowed-host <hosts>" >&2; exit 1; }

# 4. Hard equality check: the conf must point at this checkout.
source "$CONF"
[[ "${CITRI_DIR:-}" == "$DIR" ]] || {
  echo "install.conf CITRI_DIR=$CITRI_DIR but this checkout is $DIR - re-run citri-control install" >&2
  exit 1
}

# 5. Engine gem present? Otherwise install per MODE.
case "$ENGINE" in
  qwen4) ENGINE_GEM="citri-qwen4-rx7900xtx" ;;
  muse)  ENGINE_GEM="citri-museglimmer15-rx7900xtx" ;;
esac
if ! gem list -i "$ENGINE_GEM" >/dev/null 2>&1; then
  case "$MODE" in
    production)
      echo "gem $ENGINE_GEM missing — gem install (production mode)"
      gem install "$ENGINE_GEM" --no-document -q
      ;;
    development)
      REPO_DIR="$BACKEND_DIR/$ENGINE_GEM"
      [[ -d "$REPO_DIR/.git" || -f "$REPO_DIR"/*.gemspec ]] || {
        echo "backend repo not found: $REPO_DIR" >&2; exit 1; }
      echo "gem $ENGINE_GEM missing — building local repo (development mode)"
      ( cd "$REPO_DIR" && gem build *.gemspec --no-cache -q && gem install --local "$ENGINE_GEM"-*.gem --no-document -q )
      ;;
  esac
fi

# 6. Engine marker (consumed outside this repo; not configuration).
export LLM_LAB=1

CONFIG="$DIR/examples/config_${ENGINE}.ru"
cd "$DIR"
exec rackup -o 0.0.0.0 -p 8080 "$CONFIG"