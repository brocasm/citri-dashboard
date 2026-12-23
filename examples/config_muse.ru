# frozen_string_literal: true
# Production config.ru for the MuseGlimmer15/RX7900XTX engine.
# Same wiring as config_qwen4.ru (dashboard middleware + Citri server on the
# same port); switch engines by pointing the launcher script at this file.
#
# Engine parameters come from the environment:
#   CITRI_MODEL, CITRI_DRAFT (empty = engine's default draft, off if unset
#   empty via DRAFT=false), CITRI_CTX, CITRI_REASONING, CITRI_CACHE_MIB,
#   CITRI_ALLOWED_HOST.
#
# Unlike Qwen4, Muse's preset (`meta:int4`) ships its own DFlash drafter and
# mmproj in its HF cache, so draft/vision default to ON; a local GGUF path
# bypasses the Hub for the target model only.
require 'citri'
require 'citri/launcher'
require 'citri/server'
require 'citri/dashboard'
draft = ENV.fetch('CITRI_DRAFT', nil)
draft = false if draft.to_s.empty?
# nil = engine default (the preset's DFlash drafter, ON); '' or 'false' = off.
engine = Citri::Launcher.load_engine('MuseGlimmer15/RX7900XTX').new(
  model: ENV.fetch('CITRI_MODEL', 'meta:int4'),
  draft: draft,
  context_size: Integer(ENV.fetch('CITRI_CTX', '262144')),
  reasoning: ENV.fetch('CITRI_REASONING', 'high'),
  cache_size: Integer(ENV.fetch('CITRI_CACHE_MIB', '512'))
)
warn "REAL_ENGINE_READY model=#{engine.model_id} ctx=#{engine.context_size}"
use Citri::Dashboard::Middleware, engine, allowed_host: ENV.fetch('CITRI_ALLOWED_HOST', 'your-ip-or-hostname,your-fqdn')
run Citri::Server.app(engine, host: nil)