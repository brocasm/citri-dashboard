# frozen_string_literal: true
# Production config.ru for the MuseGlimmer15/RX7900XTX engine.
# Same wiring as config_qwen4.ru (dashboard middleware + Citri server on the
# same port); the unit launches it via `run_citri.sh muse production`.
#
# Engine parameters are literals here — edit this file to change them.
# allowed_host comes from the install conf (Citri::Dashboard::Config).
#
# Muse's preset (`meta:int4`) ships its own DFlash drafter and mmproj in its
# HF cache, so draft/vision default to ON. No `draft:` keyword is passed: the
# preset's drafter stays enabled. (The env-era knobs `false/off/0` that
# disabled it are gone; edit this file to change the drafter.)
require 'citri'
require 'citri/launcher'
require 'citri/server'
require 'citri/dashboard'
# Models this engine serves (read read-only by Citri::Router::Catalog; no eval).
MODELS = ['MuseGlimmer15', 'muse']
engine = Citri::Launcher.load_engine('MuseGlimmer15/RX7900XTX').new(
  model: 'meta:int4',
  context_size: 262_144, reasoning: 'high', cache_size: 6144
)
warn "REAL_ENGINE_READY model=#{engine.model_id} ctx=#{engine.context_size}"
use Citri::Dashboard::Publisher, engine,
    allowed_host: Citri::Dashboard::Config.load['CITRI_ALLOWED_HOST'], mode: 'production',
    # HF16 Option B: engine child VmRSS (this process) for the dashboard's
    # "Engine RAM (child)" card; nil when /proc is unavailable.
    engine_rss_reader: -> { File.read("/proc/#{Process.pid}/status") }
run Citri::Server.app(engine, host: nil)
