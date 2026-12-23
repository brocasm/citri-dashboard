# frozen_string_literal: true
# Production config.ru (llm-lab.service → run_citri.sh).
# Serves the Qwen4/RX7900XTX engine on 0.0.0.0:8080 with the citri-dashboard
# middleware mounted on the same port (/metrics, /metrics/stream, /monitor).
#
# The engine is a Vulkan backend (RX 7900 XTX); no ROCm/HIP setup is needed.
#
# Engine parameters come from the environment (see run_citri_qwen4.sh):
#   CITRI_MODEL, CITRI_CTX, CITRI_REASONING, CITRI_DRAFT (empty = no drafter),
#   CITRI_MMPROJ, CITRI_CACHE_MIB, CITRI_ALLOWED_HOST.
#
# allowed_host pins the exact authorities for the dashboard routes;
# everything else passes through to Citri::Server.app untouched.
require 'citri'
require 'citri/launcher'
require 'citri/server'
require 'citri/dashboard'
home = Dir.home
draft = ENV.fetch('CITRI_DRAFT', "#{home}/draft/Qwen4-35B-A3B-DFlash2-BF16.gguf")
draft = false if draft.empty?
model = ENV.fetch('CITRI_MODEL', "#{home}/llm-lab/Strata-data/models/qwen4-35b-a3b/Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS-00001-of-00002.gguf")
engine = Citri::Launcher.load_engine('Qwen4/RX7900XTX').new(
  model: model,
  mmproj: ENV.fetch('CITRI_MMPROJ', "#{File.dirname(model)}/mmproj-BF16.gguf"),
  draft: draft,
  context_size: Integer(ENV.fetch('CITRI_CTX', '262144')),
  reasoning: ENV.fetch('CITRI_REASONING', 'high'),
  cache_size: Integer(ENV.fetch('CITRI_CACHE_MIB', '6144'))
)
warn "REAL_ENGINE_READY model=#{engine.model_id} ctx=#{engine.context_size}"
use Citri::Dashboard::Middleware, engine, allowed_host: ENV.fetch('CITRI_ALLOWED_HOST', 'your-ip-or-hostname,your-fqdn'),
    mode: ENV.fetch('CITRI_MODE', 'production')
run Citri::Server.app(engine, host: nil)
