# frozen_string_literal: true

require 'open3'
require 'digest'
require 'tmpdir'
require 'fileutils'
require 'json'
require 'rbconfig'
require_relative 'rubygems'
require_relative 'config'
require_relative 'recorder'
require_relative '../router/catalog'

module Citri
  module Dashboard
    # Manual update runner (info-update-release Task C): fetches the server-
    # owned gem list from RubyGems, verifies each gem's published SHA-256,
    # installs side by side via argv `gem install` (no shell), and reports the
    # contract hash. Never raises; aborts on the first failing gem (earlier
    # installs stay side by side; old versions remain active). No ENV reads
    # (no-env gate): the gem list comes from the catalog conf, not the client.
    class Updater
      MAX_GEM_BYTES = 20 * 1024 * 1024
      BASE_GEMS = %w[citri-server citri].freeze

      VERSION_RE = /\A[0-9][0-9A-Za-z.-]*\z/
      SHA_RE = /\A\h{64}\z/

      # ponytail: flat per-gem budget — engine gems compile llama.cpp from
      # source on install (observed >180 s on cachyos, still running at the
      # kill). 900 s per gem, and UPDATE_TIMEOUT must outlive the whole list;
      # raise both together if a build ever needs more.
      INSTALL_TIMEOUT_S = 900

      # gem_install is the only writer of the process gem cache, so clearing
      # the loaded-spec cache after each install is enough to expose the
      # version just installed to the running process.
      def self.refresh_gem_cache
        Gem::Specification.reset
      rescue StandardError
        nil
      end

      def initialize(gems: nil, config_dir: nil, http_get: nil, install: nil)
        @gems = gems                       # explicit list for tests; nil = default_gems
        @config_dir = config_dir           # nil = resolve via Config.load; false = no catalog
        @http_get = http_get || ->(url, max_bytes: nil) { RubyGems.get(url, max_bytes: max_bytes) }
        @install = install || method(:gem_install)
      end

      # Contract hash; never raises:
      #   success { ok: true, installed: [{gem:, version:}, ...] }
      #   failure { ok: false, installed: [...], failed: {gem:, code: ...} }
      def update
        installed = []
        current_gem = nil
        Dir.mktmpdir do |dir|
          (@gems || default_gems).uniq.each do |gem|
            current_gem = gem
            code, version, sha, bytes = fetch_gem(gem)
            unless code.nil?
              return { ok: false, installed: installed, failed: { gem: gem, code: code } }
            end
            unless Digest::SHA256.hexdigest(bytes).casecmp?(sha)
              return { ok: false, installed: installed,
                       failed: { gem: gem, code: 'checksum_mismatch' } }
            end

            path = File.join(dir, "#{gem}-#{version}.gem")
            begin
              File.write(path, bytes)
              File.chmod(0o600, path)
              ok, _err = @install.call(path)
            rescue StandardError
              return { ok: false, installed: installed,
                       failed: { gem: gem, code: 'install_failed' } }
            end
            unless ok
              return { ok: false, installed: installed,
                       failed: { gem: gem, code: 'install_failed' } }
            end
            self.class.refresh_gem_cache
            installed << { gem: gem, version: version }
          end
        end
        { ok: true, installed: installed }
      rescue StandardError
        { ok: false, installed: installed, failed: { gem: current_gem, code: 'metadata_failed' } }
      end

      # Server-owned, ordered, unique: base gems + catalog engine gems.
      def default_gems
        (BASE_GEMS + catalog_engine_gems).compact.uniq
      end

      # Catalog entries' engine gem names; any failure (no conf, bad conf) -> [].
      def catalog_engine_gems
        return [] if @config_dir == false
        return [] if @config_dir.nil? && !File.file?(Citri::Dashboard::Config.default_path)

        conf = @config_dir ? Citri::Dashboard::Config.load(@config_dir) : Citri::Dashboard::Config.load
        dir = Citri::Dashboard::Config.config_dir(conf)
        return [] unless dir

        Citri::Router::Catalog.discover(dir).filter_map { |_name, entry| Recorder.engine_gem_name(entry[:engine]) }
      rescue StandardError
        []
      end

      # argv-only gem install (no shell) under a pgroup timeout: TERM then KILL
      # the process group. Returns [success_bool, err_string <= 200 chars].
      def gem_install(path)
        gem_cli = File.join(RbConfig::CONFIG['bindir'], 'gem')
        argv = if File.executable?(gem_cli)
                 [RbConfig.ruby, gem_cli, 'install', '--no-document', path]
               else
                 [RbConfig.ruby, '-S', 'gem', 'install', '--no-document', path]
               end
        stdout = +''
        stderr = +''
        exit_status = nil
        Open3.popen3(*argv, pgroup: true) do |_stdin, out, err, wait_thr|
          _stdin.close
          readers = [
            Thread.new { stdout << out.read },
            Thread.new { stderr << err.read }
          ]
          deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + INSTALL_TIMEOUT_S
          # wait_thr.join returns the Thread, not a Process::Status: poll
          # liveness with join(0.1) and only harvest the status via .value.
          loop do
            break if wait_thr.join(0.1)
            break if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline
          end
          unless wait_thr.join(0) # non-blocking: still running past the deadline
            # Only on timeout: TERM the process group, give it a grace period,
            # then KILL the group. (A still-running install is never signalled
            # before the deadline.)
            signal_group(wait_thr.pid, 'TERM')
            signal_group(wait_thr.pid, 'KILL') unless wait_thr.join(5)
          end
          exit_status = wait_thr.value.exitstatus
          readers.each { |t| t.join(1) }
        end
        ok = exit_status == 0
        err = stderr.to_s
        [ok, err[0, 200]]
      rescue StandardError => e
        [false, e.class.name]
      end

      private

      # Fetch one gem: metadata -> validated version/sha -> bytes (capped).
      # Returns [nil, version, sha, bytes] on success, or [code, nil, nil, nil]
      # with code in metadata_failed / download_failed. Never raises.
      def fetch_gem(gem)
        meta = begin
          JSON.parse(@http_get.call("https://rubygems.org/api/v1/gems/#{gem}.json"))
        rescue StandardError
          return ['metadata_failed', nil, nil, nil]
        end
        version = meta.is_a?(Hash) && meta['version'].is_a?(String) && meta['version'].match?(VERSION_RE) ? meta['version'] : nil
        sha = meta.is_a?(Hash) && meta['sha'].is_a?(String) && meta['sha'].match?(SHA_RE) ? meta['sha'] : nil
        return ['metadata_failed', nil, nil, nil] unless version && sha

        bytes = begin
          @http_get.call("https://rubygems.org/gems/#{gem}-#{version}.gem", max_bytes: MAX_GEM_BYTES)
        rescue StandardError
          return ['download_failed', nil, nil, nil]
        end
        return ['download_failed', nil, nil, nil] unless bytes.is_a?(String)

        [nil, version, sha, bytes]
      rescue StandardError
        ['metadata_failed', nil, nil, nil]
      end

      def signal_group(pid, sig)
        return unless pid

        Process.kill(sig, -pid)
      rescue Errno::ESRCH, Errno::EPERM
        nil
      end
    end
  end
end
