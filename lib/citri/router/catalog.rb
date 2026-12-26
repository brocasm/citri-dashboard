# frozen_string_literal: true

module Citri
  module Router
    # Read-only MODELS catalog: one anchored regex + one quoted-string scan
    # (P5-D1). No eval, no Ripper. Single-line MODELS limit is documented.
    module Catalog
      class Error < StandardError; end

      # Content class excludes `]` AND newline: the single-line limit (P5-D1)
      # means a MODELS spanning two lines must not match; /m + .*? would.
      RE = /^[ \t]*MODELS[ \t]*=[ \t]*\[([^\]\n]*)\]/

      # Mirrors RE: single-line, anchored, no eval. Only the first quoted
      # load_engine argument is captured; multi-line calls never match.
      ENGINE_RE = /^[ \t]*engine[ \t]*=[ \t]*Citri::Launcher\.load_engine\([ \t]*(?:'([^'\n]*)'|"([^"\n]*)")[ \t]*\)/

      # Returns the quoted model names in `path`, uniqed; nil when no
      # one-line `MODELS = [...]` assignment exists (a commented line never
      # matches: the regex is anchored at a real assignment).
      def self.models_in(path)
        # P5 hotfix 3: explicit UTF-8 — examples/config_*.ru carry UTF-8.
        m = RE.match(File.read(path, mode: 'r:UTF-8')) or return nil
        m[1].scan(/(?:'([^']*)'|"([^"]*)")/).flatten.compact
            .reject { |s| s.strip.empty? }.uniq
      end

      # Engine identifier ('Qwen4/RX7900XTX') from a single-line
      # `engine = Citri::Launcher.load_engine('...')` assignment; nil when
      # absent, commented, empty, or spanning lines. Pure file parsing.
      def self.engine_in(path)
        m = ENGINE_RE.match(File.read(path, mode: 'r:UTF-8')) or return nil
        s = (m[1] || m[2]).to_s.strip
        s.empty? ? nil : s
      end

      # Hash[backend => {ru:, models:}] from the config dir's config_*.ru
      # (sorted, deterministic). cfg-dir hotfix: `dir` is the productive config
      # dir (~/.config/citri-server or CITRI_CONFIG_DIR) — the .ru files live
      # at its ROOT, not in an examples/ subdir. config_dashboard.ru is skipped
      # by name; a backend with
      # nil models is warned once and stays startable by name (P5-D2). A
      # duplicate alias across two files is fatal, naming both (P5-D3).
      def self.discover(dir)
        catalog = {}
        owner = {}
        Dir.glob(File.join(dir, 'config_*.ru')).sort.each do |ru|
          name = File.basename(ru, '.ru').sub('config_', '')
          next if name == 'dashboard'

          models = models_in(ru)
          warn "citri-server: #{ru} declares no MODELS (unroutable, startable by name)" if models.nil?
          (models || []).each do |model|
            if (other = owner[model])
              raise Error, "duplicate model #{model.inspect} in #{other} and #{ru}"
            end
            owner[model] = ru
          end
          catalog[name] = { ru: ru, models: models, engine: engine_in(ru) }
        end
        catalog
      end
    end
  end
end
