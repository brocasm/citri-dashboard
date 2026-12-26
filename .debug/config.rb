# frozen_string_literal: true

# Conf-file reader (Phase 4, R-12): the installation conf written by
# `citri-control install` to ~/.config/citri-server/server.conf. The conf is
# root-written, holds no secrets (CITRI_CONTROL_TOKEN_FILE is a path, never the
# token), and is parsed here WITHOUT evaluation: no eval, no YAML, no
# Shellwords — a strict line regex over seven known keys. Bash consumers `source`
# the same file; the parity is covered by test/config_test.rb.
module Citri
  module Dashboard
    module Config
      # The seven required keys, in generated-file order (D-03). The four
      # Phase-5 optional keys follow (generated-file order matters: the
      # installer writes them in this order, W3-T1).
      KEYS = %w[CITRI_USER CITRI_DIR CITRI_ALLOWED_HOST CITRI_PUBLISHER_URL
                CITRI_CONTROL_SOCKET CITRI_CONTROL_TOKEN_FILE CITRI_CONTROL_AUDIT_LOG].freeze
      # Optional keys (Phase 5): accepted, never required, and written by the
      # installer when provided. Empty value = absent for the consumer.
      # HF11: CITRI_API_KEY (renamed from CITRI_BEARER_TOKEN — the HTTP header
      # stays `Authorization: Bearer`, the OpenAI standard): the monolith's
      # session token (P5-D7); empty = every
      # route passes (Router::Session contract) — it is the ONE inline
      # credential the conf may hold (P5-D7/R-21); the daemon token lives at
      # CITRI_CONTROL_TOKEN_FILE (a path, never the value).
      # P5 hotfix 10: CITRI_PORT — the listen port (integer 1-65535); empty or
      # absent = the 8080 default. CLI --port/--set override it.
      # cfg-dir hotfix: CITRI_CONFIG_DIR — the productive config dir holding
      # server.conf, the token and the config_*.ru backend templates; empty or
      # absent = default_dir (~/.config/citri-server). Appended LAST so the
      # generated-file order of the earlier keys does not churn.
      OPTIONAL = %w[CITRI_AUTOUP_BACKENDS CITRI_API_KEY CITRI_BUSY_STRICT CITRI_AUTO_SWITCH CITRI_PORT CITRI_CONFIG_DIR].freeze
      OPTIONAL_KEYS = OPTIONAL

      class Error < StandardError; end

      # cfg-dir hotfix: productive config lives OUTSIDE the repo checkout so a
      # plain `git pull` never modifies or clobbers it. Repo `examples/` stays
      # the stock template/base directory.
      def self.default_dir(home = Dir.home)
        File.join(home, '.config', 'citri-server')
      end

      def self.default_path
        File.join(default_dir, 'server.conf')
      end

      # The config dir for a parsed conf: explicit non-empty CITRI_CONFIG_DIR
      # wins, else the default dir. Runtime config discovery (Catalog) reads
      # config_*.ru from HERE, never from CITRI_DIR/examples.
      def self.config_dir(conf)
        dir = conf['CITRI_CONFIG_DIR'].to_s
        dir.empty? ? default_dir : dir
      end

      # Parse the conf at `path` (default: `default_path`) into a
      # Hash[String => String] keyed by the seven names.
      def self.load(path = nil)
        path ||= default_path
        unless File.file?(path)
          raise Error, "missing #{path} - run: citri-control install --allowed-host <hosts>"
        end

        values = {}
        # P5 hotfix 3: explicit UTF-8 — systemd has no LANG, so
        # default_external is US-ASCII while the generated conf carries a
        # UTF-8 em-dash header (and possibly non-ASCII user/host names).
        File.readlines(path, chomp: true, mode: 'r:UTF-8').each_with_index do |line, i|
          stripped = line.strip
          next if stripped.empty? || stripped.start_with?('#')

          match = stripped.match(/\A([A-Z][A-Z0-9_]*)=(.*)\z/)
          if match.nil?
            raise Error, "malformed line #{i + 1}: #{stripped}"
          end

          key, raw = match[1], match[2]
          unless (KEYS + OPTIONAL).include?(key)
            raise Error, "unknown key #{key} on line #{i + 1} (allowed: #{(KEYS + OPTIONAL).join(', ')})"
          end

          # Strip one wrapping pair of single quotes; keep anything else
          # verbatim (tolerates hand-edited unquoted values).
          values[key] = raw[/\A'(.*)'\z/, 1] || raw
        end

        # Only the seven required keys are checked (the four optional ones are
        # absent-tolerant: consumers fetch with '' default).
        missing = KEYS.reject { |k| values.key?(k) }
        unless missing.empty?
          raise Error, "missing key(s) in #{path}: #{missing.join(', ')}"
        end

        values
      end

      # Boolean parsing happens at the consumer, never here: one helper over
      # the conf's string values. 'true' (any case) is truthy; everything else
      # (including nil and '') is falsy.
      def self.truthy?(value)
        value.is_a?(String) && value.downcase == 'true'
      end

      # HF14 hot-settings writer: flip one key's value in place (replace the
      # existing `KEY='value'` line, or insert after the last key line when
      # absent) and rewrite the file atomically (tmp + rename in the same
      # directory). Other lines are never reordered or re-quoted; the single-
      # quote shape the parser (and bash `source`) expects is preserved. Any
      # write failure raises Config::Error — a clean refusal, never a silent
      # crash (root-owned conf: a non-root process gets the error code back).
      def self.set_key(path, key, value)
        unless (KEYS + OPTIONAL).include?(key)
          raise Error, "cannot write unknown key #{key} (allowed: #{(KEYS + OPTIONAL).join(', ')})"
        end
        unless File.file?(path)
          raise Error, "cannot write #{path} - missing conf (run: citri-control install)"
        end

        line = "#{key}='#{value}'\n"
        replaced = false
        body = File.readlines(path, mode: 'r:UTF-8').each_with_index.map do |l, i|
          next l unless l.match?(/\A#{key}=/)
          replaced = true
          line
        end
        body.insert(body.rindex { |l| l.match?(/\A[A-Z][A-Z0-9_]*=/) }.to_i + 1, line) unless replaced

        tmp = "#{path}.#{Process.pid}.tmp"
        File.write(tmp, body.join, mode: 'w:UTF-8')
        File.rename(tmp, path)
      rescue SystemCallError, IOError => e
        raise Error, "cannot write #{path}: #{e.message}"
      ensure
        File.delete(tmp) if tmp && File.exist?(tmp)
      end
    end
  end
end
