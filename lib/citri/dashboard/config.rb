# frozen_string_literal: true

# Conf-file reader (Phase 4, R-12): the installation conf written by
# `citri-control install` to ~/.config/citri-control/install.conf. The conf is
# root-written, holds no secrets (CITRI_CONTROL_TOKEN_FILE is a path, never the
# token), and is parsed here WITHOUT evaluation: no eval, no YAML, no
# Shellwords — a strict line regex over seven known keys. Bash consumers `source`
# the same file; the parity is covered by test/config_test.rb.
module Citri
  module Dashboard
    module Config
      # The seven required keys, in generated-file order (D-03).
      KEYS = %w[CITRI_USER CITRI_DIR CITRI_ALLOWED_HOST CITRI_PUBLISHER_URL
                CITRI_CONTROL_SOCKET CITRI_CONTROL_TOKEN_FILE CITRI_CONTROL_AUDIT_LOG].freeze
      # Optional keys accepted but never required or written by the installer.
      # CITRI_BEARER_TOKEN: the monolith's session token (Phase 5 W2); empty =
      # every route passes (Router::Session contract). The conf still holds no
      # secrets: the daemon token lives in CITRI_CONTROL_TOKEN_FILE.
      OPTIONAL_KEYS = %w[CITRI_BEARER_TOKEN].freeze

      class Error < StandardError; end

      def self.default_path
        File.join(Dir.home, '.config', 'citri-control', 'install.conf')
      end

      # Parse the conf at `path` (default: `default_path`) into a
      # Hash[String => String] keyed by the seven names.
      def self.load(path = nil)
        path ||= default_path
        unless File.file?(path)
          raise Error, "missing #{path} - run: sudo citri-control install --allowed-host <hosts>"
        end

        values = {}
        File.readlines(path, chomp: true).each_with_index do |line, i|
          stripped = line.strip
          next if stripped.empty? || stripped.start_with?('#')

          match = stripped.match(/\A([A-Z][A-Z0-9_]*)=(.*)\z/)
          if match.nil?
            raise Error, "malformed line #{i + 1}: #{stripped}"
          end

          key, raw = match[1], match[2]
          unless (KEYS + OPTIONAL_KEYS).include?(key)
            raise Error, "unknown key #{key} on line #{i + 1} (allowed: #{(KEYS + OPTIONAL_KEYS).join(', ')})"
          end

          # Strip one wrapping pair of single quotes; keep anything else
          # verbatim (tolerates hand-edited unquoted values).
          values[key] = raw[/\A'(.*)'\z/, 1] || raw
        end

        missing = KEYS.reject { |k| values.key?(k) }
        unless missing.empty?
          raise Error, "missing key(s) in #{path}: #{missing.join(', ')}"
        end

        values
      end
    end
  end
end
