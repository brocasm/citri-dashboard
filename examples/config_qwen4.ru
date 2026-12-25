# frozen_string_literal: true
# Production config.ru (citri-qwen4.service → run_citri.sh qwen4 production).
# Serves the Qwen4/RX7900XTX engine on 0.0.0.0:8080 with the citri-server
# middleware mounted on the same port (/metrics, /metrics/stream, /monitor).
#
# The engine is a Vulkan backend (RX 7900 XTX); no ROCm/HIP setup is needed.
#
# Engine parameters are literals here — edit this file to change them.
# allowed_host comes from the install conf (Citri::Dashboard::Config).
require 'citri'
require 'citri/launcher'
require 'citri/server'
require 'citri/dashboard'
home = Dir.home
MODEL = File.join(home, 'llm-lab/Strata-data/models/qwen4-35b-a3b/Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS-00001-of-00002.gguf')
DRAFT = File.join(home, 'draft/Qwen4-35B-A3B-DFlash2-BF16.gguf')
MMPROJ = File.join(File.dirname(MODEL), 'mmproj-BF16.gguf')
abort "model not found: #{MODEL} (edit #{__FILE__})" unless File.file?(MODEL)
abort "draft not found: #{DRAFT} (edit #{__FILE__})" unless File.file?(DRAFT)
# Models this engine serves (read read-only by Citri::Router::Catalog; no eval).
MODELS = ['Qwen4 35B A3B GSQ-RCO', 'qwen4-35b'] # 2 alias → même .gguf
engine = Citri::Launcher.load_engine('Qwen4/RX7900XTX').new(
  model: MODEL, mmproj: MMPROJ, draft: DRAFT,
  context_size: 262_144, reasoning: 'high', cache_size: 6144
)
warn "REAL_ENGINE_READY model=#{engine.model_id} ctx=#{engine.context_size}"
use Citri::Dashboard::Publisher, engine,
    allowed_host: Citri::Dashboard::Config.load['CITRI_ALLOWED_HOST'], mode: 'production',
    # HF16 Option B: engine child VmRSS (this process) for the dashboard's
    # "Engine RAM (child)" card; nil when /proc is unavailable.
    engine_rss_reader: -> { File.read("/proc/#{Process.pid}/status") }
run Citri::Server.app(engine, host: nil)
