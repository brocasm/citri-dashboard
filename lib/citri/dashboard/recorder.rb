# frozen_string_literal: true

require 'net/http'
require 'json'
require 'uri'
require 'open3'
require_relative 'config'
require_relative '../router/catalog'

module Citri
  module Dashboard
    # Bounded observe recorder for a Citri engine (citri >= 0.1.4).
    # One mutex + one ConditionVariable guard history, totals, live state,
    # version and subscriber count. The observer path only takes the mutex,
    # updates a few fields, bumps @version and broadcasts; it never raises
    # back to the engine and never fabricates cache identity values.
    class Recorder
      PHASES = {
        reasoning_content: 'thinking',
        content: 'writing',
        tool_calls: 'tool_call'
      }.freeze

      IDLE_LIVE = {
        state: 'idle', busy: false, id: nil, elapsed_s: 0.0, prompt_tokens: 0,
        prompt_processed: 0, prompt_total: 0, max_output_tokens: nil,
        output_pieces: 0, tok_s: 0.0, phase: nil, park: nil
      }.freeze

      EMPTY_STATS = { mean: 0.0, median: 0.0, p95: 0.0, min: 0.0, max: 0.0, n: 0 }.freeze

      UPDATE_TTL_S = 300

      NIL_UPDATE = { available: nil, latest: nil, checked_at: nil }.freeze

      attr_reader :keepalive_interval, :min_interval, :max_subscribers,
                  :history_limit, :snapshot_limit

      def initialize(engine, history_limit: 500, snapshot_limit: 12, max_subscribers: 8,
                     keepalive_interval: 15.0, min_interval: 0.1,
                     monotonic_clock: -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) },
                     wall_clock: -> { Time.now.to_f },
                     meminfo_path: '/proc/meminfo',
                     rss_kb: -> { parent_process_rss_kb },
                       engine_rss_reader: nil,
                      mode: 'production',
                      dashboard_repo: 'brocasm/citri-server',
                      http_get: ->(url) { github_get(url) },
                      config_dir: nil,
                      rubygems_http_get: ->(url) { rubygems_get(url) })
        raise ArgumentError, 'engine must respond to #observe (citri >= 0.1.4 required)' unless engine.respond_to?(:observe)

        @history_limit = history_limit
        @snapshot_limit = snapshot_limit
        @max_subscribers = max_subscribers
        @keepalive_interval = keepalive_interval
        @min_interval = min_interval
        @monotonic_clock = monotonic_clock
        @wall_clock = wall_clock
        @meminfo_path = meminfo_path
        @rss_kb = rss_kb
        @engine_rss_reader = engine_rss_reader
        @mode = mode.to_s
        @dashboard_repo = dashboard_repo
        @http_get = http_get
        # config_dir: String = use that dir; nil = resolve once lazily from
        # Config.load (deployed .ru files can't be relied on to pass it);
        # false = discovery disabled. Resolved once per Recorder — a new
        # config_*.ru shows after the engine child restarts (ponytail).
        @config_dir = config_dir
        @rubygems_http_get = rubygems_http_get
        # TTL cache of update-check results, keyed per repo. ponytail: process-
        # global, no per-instance isolation; per-recorder cache if a test needs it.
        @update_cache = {}

        @lock = Mutex.new
        @cv = ConditionVariable.new
        @history = []
        @totals = { requests: 0, prompt_tokens: 0, cached_tokens: 0, output_tokens: 0,
                    prompt_ms: 0.0, decode_ms: 0.0, drafts_offered: 0, drafts_accepted: 0 }
        @active = nil
        @last_prompt_tokens = 0
        @version = 0
        @subscribers = 0
        @closing = false
        @engine_info = read_engine_info(engine)

        engine.observe { |event, fields| record(event, fields) }
      end

      def monotonic
        @monotonic_clock.call
      end

      def version
        @lock.synchronize { @version }
      end

      def wait(seen_version, timeout = nil)
        @lock.synchronize do
          return @version if @closing || @version != seen_version

          @cv.wait(@lock, timeout) if timeout && !@closing
          @version
        end
      end

      def reserve_subscriber
        @lock.synchronize do
          return false if @closing || @subscribers >= @max_subscribers

          @subscribers += 1
          true
        end
      end

      # Shutdown handshake: sets the closing flag and wakes every blocked
      # #wait (and every SSE body loop checking #closing?). Idempotent.
      def close
        @lock.synchronize { @closing = true; @cv.broadcast }
      end

      def closing?
        @lock.synchronize { @closing }
      end

      def release_subscriber
        @lock.synchronize { @subscribers -= 1 if @subscribers > 0 }
      end

      def subscriber_count
        @lock.synchronize { @subscribers }
      end

      def engine_info
        @engine_info.dup
      end

      def record(event, fields)
        return unless fields.is_a?(Hash)

        @lock.synchronize do
          case event
          when :start then handle_start(fields)
          when :progress then handle_progress(fields)
          when :finish then handle_finish(fields)
          end
          @version += 1
          @cv.broadcast
        end
      rescue StandardError => e
        warn "citri-server: observer failed on #{event}: #{e.class}: #{e.message}"
      end

      def snapshot(all_requests: false, limit: nil)
        now = @monotonic_clock.call
        active = nil
        kept = 0
        entries = nil
        totals = nil
        last_prompt = 0
        @lock.synchronize do
          active = @active && @active.dup
          kept = @history.size
          entries = @history.map(&:dup)
          totals = @totals.dup
          last_prompt = @last_prompt_tokens
        end

        requests = entries.reverse
        cap = if limit.is_a?(Integer) && limit > 0
                [limit, @history_limit].min
              elsif all_requests
                requests.size
              else
                @snapshot_limit
              end
        requests = requests.first(cap)

        finish_counts = {}
        entries.each { |e| finish_counts[e[:finish]] = (finish_counts[e[:finish]] || 0) + 1 }

        {
          engine: @engine_info.dup,
          live: build_live(active, last_prompt, now),
          requests: requests,
          requests_kept: kept,
          totals: totals,
          stats: compute_stats(entries),
          finish_counts: finish_counts,
          time: @wall_clock.call.round(3),
          # ponytail: /proc read per snapshot (SSE ~0.1 s floor); add a TTL
          # cache only if profiling shows it matters.
          system: read_system_memory,
          info: build_info
        }
      end

      private

      def handle_start(fields)
        id = fields[:id]
        return unless id.is_a?(String)

        warn "citri-server: dropping stale active request #{@active[:id]}" if @active
        prompt = int_value(fields[:prompt_tokens], 0)
        @active = {
          id: string_value(id, 256), state: 'prefill', phase: 'prefill',
          started_at: @monotonic_clock.call,
          wall_time: @wall_clock.call.round(3),
          prompt_tokens: prompt, total: prompt, processed: 0,
          max_output_tokens: fields[:limit].is_a?(Integer) ? fields[:limit] : nil,
          prefill_t0: nil, prefill_base: nil, output_pieces: 0,
          park: opt_int(fields, :cache_session),
          cache_key: opt_string(fields, :cache_key),
          conversation_id: opt_string(fields, :conversation_id)
        }
      end

      def handle_progress(fields)
        active = @active
        return unless active

        id = fields[:id]
        return unless id.is_a?(String) && string_value(id, 256) == active[:id]

        if fields.key?(:field)
          active[:state] = 'decode'
          active[:phase] = PHASES[fields[:field]]
          active[:output_pieces] += 1
          active[:processed] = active[:total]
        elsif fields.key?(:processed)
          return if active[:state] == 'decode'

          if active[:prefill_t0].nil?
            active[:prefill_t0] = @monotonic_clock.call
            active[:prefill_base] = int_value(fields[:processed], 0)
          end
          active[:processed] = int_value(fields[:processed], active[:processed])
          active[:total] = int_value(fields[:total], active[:total])
          active[:prompt_tokens] = active[:total]
          active[:park] = opt_int(fields, :cache_session) if fields.key?(:cache_session)
        end
      end

      def handle_finish(fields)
        active = @active
        return unless active

        id = fields[:id]
        return unless id.is_a?(String) && string_value(id, 256) == active[:id]

        usage = fields[:usage].is_a?(Hash) ? fields[:usage] : nil
        timings = fields[:timings].is_a?(Hash) ? fields[:timings] : nil

        finish = fields[:finish].is_a?(String) ? string_value(fields[:finish], 64) : 'unknown'
        error_class = fields[:error].is_a?(String) ? string_value(fields[:error], 200) : nil

        prompt_tokens = usage && usage[:prompt_tokens].is_a?(Integer) ? usage[:prompt_tokens] : active[:prompt_tokens]
        cached_tokens = if usage && usage[:prompt_tokens_details].is_a?(Hash) &&
                           usage[:prompt_tokens_details][:cached_tokens].is_a?(Integer)
                          usage[:prompt_tokens_details][:cached_tokens]
                        elsif timings && timings[:cache_n].is_a?(Integer)
                          timings[:cache_n]
                        else
                          0
                        end
        output_tokens = timings && timings[:predicted_n].is_a?(Integer) ? timings[:predicted_n] : 0
        prompt_ms = num_value(timings && timings[:prompt_ms], 0.0)
        decode_ms = num_value(timings && timings[:predicted_ms], 0.0)
        prefill_tok_s = prompt_ms > 0 ? ((prompt_tokens - cached_tokens) / (prompt_ms / 1000.0)).round(2) : 0.0
        rate = timings && timings[:predicted_per_second]
        decode_tok_s = (rate.is_a?(Numeric) && rate.finite?) ? rate.to_f.round(2) : 0.0
        drafts_offered = timings && timings[:draft_n].is_a?(Integer) ? timings[:draft_n] : 0
        drafts_accepted = timings && timings[:draft_n_accepted].is_a?(Integer) ? timings[:draft_n_accepted] : 0

        cache_key = fields.key?(:cache_key) ? opt_string(fields, :cache_key) : active[:cache_key]
        conversation_id = fields.key?(:conversation_id) ? opt_string(fields, :conversation_id) : active[:conversation_id]
        cache_session = fields.key?(:cache_session) ? opt_int(fields, :cache_session) : active[:park]
        cache_cause = compute_cache_cause(cached_tokens, cache_key, cache_session)

        entry = {
          id: active[:id], time: active[:wall_time],
          duration_s: (@monotonic_clock.call - active[:started_at]).round(3),
          finish: finish,
          prompt_tokens: prompt_tokens, cached_tokens: cached_tokens, output_tokens: output_tokens,
          prompt_ms: prompt_ms, decode_ms: decode_ms,
          prefill_tok_s: prefill_tok_s, decode_tok_s: decode_tok_s,
          error_class: error_class,
          drafts_offered: drafts_offered, drafts_accepted: drafts_accepted,
          cache_key: cache_key, conversation_id: conversation_id,
          cache_session: cache_session, cache_cause: cache_cause
        }

        @history << entry
        @history.shift while @history.size > @history_limit
        @totals[:requests] += 1
        @totals[:prompt_tokens] += entry[:prompt_tokens]
        @totals[:cached_tokens] += entry[:cached_tokens]
        @totals[:output_tokens] += entry[:output_tokens]
        @totals[:prompt_ms] += entry[:prompt_ms]
        @totals[:decode_ms] += entry[:decode_ms]
        @totals[:drafts_offered] += entry[:drafts_offered]
        @totals[:drafts_accepted] += entry[:drafts_accepted]
        @last_prompt_tokens = entry[:prompt_tokens]
        @active = nil
      end

      def compute_cache_cause(cached_tokens, cache_key, cache_session)
        return nil if cached_tokens > 0

        if cache_key.nil? && !cache_session.nil?
          prior = find_prior(:cache_session, cache_session)
          return (prior && prior[:cached_tokens] > 0) ? 'prefix_diverged' : 'cold_start'
        end
        unless cache_key.nil?
          prior = find_prior(:cache_key, cache_key)
          return (prior && prior[:cached_tokens] > 0) ? 'prefix_diverged' : 'key_changed'
        end
        nil
      end

      def find_prior(key, value)
        prior = nil
        @history.reverse_each { |entry| if entry[key] == value then prior = entry; break end }
        prior
      end

      def build_live(active, last_prompt, now)
        return IDLE_LIVE.merge(prompt_tokens: last_prompt) unless active

        tok_s = if active[:state] == 'decode'
                  nil
                elsif active[:prefill_t0] && now > active[:prefill_t0]
                  ((active[:processed] - active[:prefill_base]) / (now - active[:prefill_t0])).round(2)
                else
                  0.0
                end
        {
          state: active[:state], busy: true, id: active[:id],
          elapsed_s: (now - active[:started_at]).round(3),
          prompt_tokens: active[:prompt_tokens],
          prompt_processed: active[:processed], prompt_total: active[:total],
          max_output_tokens: active[:max_output_tokens],
          output_pieces: active[:output_pieces], tok_s: tok_s,
          phase: active[:phase], park: active[:park]
        }
      end

      def compute_stats(entries)
        {
          decode_tok_s: aggregate(entries.map { |e| e[:decode_tok_s] }),
          prompt_tok_s: aggregate(entries.map { |e| e[:prefill_tok_s] }),
          wall_s: aggregate(entries.map { |e| e[:duration_s] })
        }
      end

      def aggregate(samples)
        samples = samples.select { |v| v.is_a?(Numeric) && v > 0 }
        return EMPTY_STATS.dup if samples.empty?

        sorted = samples.sort
        n = sorted.size
        {
          mean: (sorted.sum / n).round(2),
          median: percentile(sorted, 0.5).round(2),
          p95: percentile(sorted, 0.95).round(2),
          min: sorted.first.round(2),
          max: sorted.last.round(2),
          n: n
        }
      end

      def percentile(sorted, q)
        rank = q * (sorted.size - 1)
        lo = rank.floor
        hi = rank.ceil
        return sorted[lo].to_f if lo == hi

        sorted[lo] + (rank - lo) * (sorted[hi] - sorted[lo])
      end

      # Honest /proc/meminfo read: missing/unreadable file or a missing key
      # yields nil for that key, never a fabricated value; never raises.
      def read_system_memory
        rss = begin
          int_value(@rss_kb.call, nil)
        rescue StandardError
          nil
        end
        # Engine child VmRSS (the Recorder's own process). Injected reader
        # (returns /proc/<pid>/status content) overrides; default is self RSS
        # so deployed .ru files without a reader still report the engine tile.
        # Nil on failure (pid gone); never raises.
        engine_rss = begin
          if @engine_rss_reader
            raw = @engine_rss_reader.call
            raw && (m = raw[/VmRSS:\s+(\d+)\s+kB/, 1]) ? m.to_i : nil
          else
            pid_rss_kb(Process.pid)
          end
        rescue StandardError
          nil
        end
        total = nil
        available = nil
        begin
          File.foreach(@meminfo_path) do |line|
            case line
            when /\AMemTotal:\s*(\d+)\s*kB/ then total = Regexp.last_match(1).to_i
            when /\AMemAvailable:\s*(\d+)\s*kB/ then available = Regexp.last_match(1).to_i
            end
          end
        rescue StandardError
          total = available = nil
        end
        # Both RSS keys always present; nil = unreadable, never fabricated.
        { total_kb: total, available_kb: available, process_rss_kb: rss,
          engine_rss_kb: engine_rss }
      end

      # Process RSS without Process.getrusage, which is absent on some Ruby
      # builds (production gpu-box Ruby 3.4 raises NoMethodError). Read /proc
      # directly: /proc/<pid>/status VmRSS is already in kB; /proc/<pid>/statm
      # resident pages need the page size. Never fabricates: nil when every
      # source is unavailable, the PID is gone, or the read shows a zombie
      # (VmRSS 0 kB). `proc_root` is injectable for tests.
      def pid_rss_kb(pid, proc_root: '/proc')
        status = (File.read(File.join(proc_root, pid.to_s, 'status')) rescue nil)
        if status && (m = status[/VmRSS:\s+(\d+)\s+kB/, 1])
          return m.to_i.positive? ? m.to_i : nil
        end
        statm = (File.read(File.join(proc_root, pid.to_s, 'statm')).split rescue nil)
        # statm is in pages; Linux default page size is 4 KiB (x86-64/ARM64).
        return statm[1].to_i * 4 if statm && statm[1]
        nil
      end

      # This process (the engine child hosting the Recorder).
      def self_process_rss_kb
        rss = pid_rss_kb(Process.pid)
        # ponytail: getrusage fallback is self-only, so it cannot serve the
        # parent read; keep it here for the engine tile.
        return rss if rss
        Process.respond_to?(:getrusage) ? Process.getrusage(Process::RUSAGE_SELF).maxrss : nil
      end

      # Parent process RSS: the monolith (router + dashboard) that spawned
      # this engine child. PPID 1 (reparented to init after the monolith dies
      # or on direct rackup) and vanished PIDs yield nil — never the engine's
      # own RSS and never a fabricated value.
      def parent_process_rss_kb(ppid = Process.ppid)
        return nil if ppid.nil? || ppid <= 1

        pid_rss_kb(ppid)
      end

      def read_engine_info(engine)
        model = engine.respond_to?(:model_id) ? engine.model_id : nil
        model = model.is_a?(String) ? string_value(model, 256) : nil
        context = engine.respond_to?(:context_size) ? engine.context_size : nil
        context = context.is_a?(Integer) ? context : nil
        images = false
        begin
          properties = engine.respond_to?(:properties) ? engine.properties : nil
          images = properties.is_a?(Hash) && properties.dig(:modalities, :vision) ? true : false
        rescue StandardError
          images = false
        end
        { model: model, max_context: context, images: images }
      end

      # Info envelope for the dashboard Info tab: installed gem version, this
      # gem's version, injected mode, update availability (citri + backends
      # via RubyGems, dashboard via GitHub) and the backend inventory.
      # Never fabricates: unknown stays nil; update checks never raise into
      # the snapshot path and are TTL-cached per key (one fetch per 5 min per
      # key at most, regardless of snapshot/SSE rate). Additive: `backends`
      # is new; old frontends ignore it.
      def build_info
        {
          citri_version: installed_gem_version,
          dashboard_version: VERSION,
          mode: @mode,
          updates: {
            citri: rubygems_update_status('citri', installed_gem_version),
            dashboard: update_status(@dashboard_repo, :dashboard)
          },
          backends: backends_info
        }
      end

      def installed_gem_version
        installed_version('citri')
      end

      # Loaded spec first, else installed spec; nil when absent (never raises).
      def find_spec(name)
        Gem.loaded_specs[name] || Gem::Specification.find_by_name(name)
      rescue StandardError, LoadError # Gem::MissingSpecError is a LoadError, not StandardError
        nil
      end

      # Engine identifier -> gem name by convention:
      #   'Qwen4/RX7900XTX' -> 'citri-qwen4-rx7900xtx'
      #   'MuseGlimmer15/RX7900XTX' -> 'citri-museglimmer15-rx7900xtx'
      # Installed spec present: accept only if spec.files lists
      #   lib/citri/engine/<downcased engine>.rb ; absent spec: keep candidate
      #   (installed nil).
      def engine_gem(engine)
        return nil unless engine.is_a?(String) && !engine.empty?

        candidate = "citri-#{engine.downcase.tr('/', '-')}"
        spec = find_spec(candidate)
        return candidate unless spec

        spec.files.include?("lib/citri/engine/#{engine.downcase}.rb") ? candidate : nil
      rescue StandardError
        nil
      end

      def installed_version(gem)
        spec = find_spec(gem)
        spec && spec.version && spec.version.to_s
      rescue StandardError
        nil
      end

      def loaded_engine_gems
        Gem.loaded_specs.keys.select { |k| k.start_with?('citri-') && k != 'citri-server' }.sort
      rescue StandardError
        []
      end

      def active_engine_gem
        loaded_engine_gems.first
      end

      # Config dir resolved once per Recorder; nil/false disables discovery
      # (tests / no conf). Errors are swallowed: backends discovery must never
      # break the snapshot path.
      def resolved_config_dir
        return @config_dir if @config_dir
        return @resolved_config_dir if @config_dir_checked

        @config_dir_checked = true
        @resolved_config_dir = Citri::Dashboard::Config.config_dir(Citri::Dashboard::Config.load)
      rescue StandardError
        @resolved_config_dir = nil
      end

      def backends_catalog
        return @backends_catalog if defined?(@backends_catalog)

        dir = resolved_config_dir
        @backends_catalog = dir ? Citri::Router::Catalog.discover(dir) : {}
      rescue StandardError
        @backends_catalog = {}
      end

      # Catalog → rows in discover order (sorted by file name), else the
      # loaded-specs fallback when the catalog is empty/unknown. Active
      # precedence: (1) catalog entry whose resolved gem equals
      # active_engine_gem; (2) engine.model_id in a catalog entry's models;
      # (3) none. At most one active: true.
      def backends_info
        cat = backends_catalog
        active_gem = active_engine_gem
        if cat.empty?
          return loaded_engine_gems.map do |gem|
            installed = installed_version(gem)
            { name: gem.delete_prefix('citri-'), engine: nil, gem: gem, installed: installed,
              active: gem == active_gem,
              updates: rubygems_update_status(gem, installed) }
          end
        end

        active = nil
        unless active_gem.nil?
          active = cat.find { |_n, e| engine_gem(e[:engine]) == active_gem }&.first
        end
        if active.nil?
          model = @engine_info[:model]
          active = cat.find { |_n, e| model && (e[:models] || []).include?(model) }&.first
        end

        cat.map do |name, entry|
          gem = engine_gem(entry[:engine])
          installed = gem ? installed_version(gem) : nil
          { name: name, engine: entry[:engine], gem: gem, installed: installed,
            active: name == active,
            updates: gem ? rubygems_update_status(gem, installed) : NIL_UPDATE.dup }
        end
      end

      # RubyGems update status, TTL-cached per "rubygems:<gem>" key shared
      # with GitHub keys in @update_cache. Any failure → all-nil, never raises.
      # Assumption: RubyGems' `version` field is the latest non-prerelease
      # release by RubyGems definition; no client-side prerelease filter.
      def rubygems_update_status(gem, installed)
        key = "rubygems:#{gem}"
        cached = @update_cache[key]
        now = @wall_clock.call
        return cached[:result] if cached && now - cached[:at] < UPDATE_TTL_S

        result = check_rubygems_update(gem, installed)
        @update_cache[key] = { at: now, result: result }
        result
      rescue StandardError
        NIL_UPDATE.dup
      end

      def check_rubygems_update(gem, installed)
        data = JSON.parse(@rubygems_http_get.call("https://rubygems.org/api/v1/gems/#{gem}.json"))
        version = data.is_a?(Hash) && data['version'].is_a?(String) && !data['version'].empty? ? data['version'] : nil
        return NIL_UPDATE.dup unless version

        latest_v = parse_version(version)
        installed_v = parse_version(installed)
        { available: latest_v && installed_v ? ((latest_v <=> installed_v) == 1) : nil,
          latest: version, checked_at: @wall_clock.call.to_f.round(3) }
      rescue StandardError
        NIL_UPDATE.dup
      end

      # Stdlib Net::HTTP GET of a RubyGems API URL. Hardened: https-only, the
      # host must be exactly rubygems.org and the path must be the single
      # /api/v1/gems/<gem>.json endpoint (versions endpoint unused → not
      # allowlisted). Follows up to 3 redirects, re-validating on every hop.
      # Raises on anything unexpected; callers rescue.
      def rubygems_get(url)
        uri = validate_rubygems_uri(url)
        4.times do
          response = Net::HTTP.start(uri.host, uri.port, use_ssl: true, open_timeout: 5, read_timeout: 5) do |http|
            request = Net::HTTP::Get.new(uri)
            request['accept'] = 'application/json'
            http.request(request)
          end
          return response.body.to_s if response.is_a?(Net::HTTPSuccess)
          if response.is_a?(Net::HTTPRedirection) && response['location']
            uri = validate_rubygems_uri(URI.join(uri, response['location']))
            next
          end
          raise "rubygems responded #{response.code}"
        end
        raise 'too many rubygems redirects'
      end

      def validate_rubygems_uri(url)
        uri = URI.parse(url.to_s)
        raise ArgumentError, 'only https rubygems.org URLs allowed' unless uri.is_a?(URI::HTTPS)
        raise ArgumentError, 'host must be rubygems.org' unless uri.host == 'rubygems.org'
        unless uri.path.match?(%r{\A/api/v1/gems/[a-z0-9][a-z0-9._-]*\.json\z}) && uri.query.nil?
          raise ArgumentError, 'path not a rubygems gem metadata endpoint'
        end

        uri
      end

      # available: true when the remote tip differs from the local checkout,
      # false when identical, nil when it cannot be verified (no local checkout
      # for a gem, network failure, unexpected payload). latest is the remote
      # tip sha, checked_at an epoch or nil. Never raises.
      def update_status(repo, local_kind)
        key = "#{local_kind}:#{repo}"
        cached = @update_cache[key]
        now = @wall_clock.call
        return cached[:result] if cached && now - cached[:at] < UPDATE_TTL_S

        result = check_repo_updates(repo, local_kind)
        @update_cache[key] = { at: now, result: result }
        result
      rescue StandardError
        # Cache failures too: a failing fallback fetch must not retry per snapshot.
        @update_cache[key] = { at: @wall_clock.call, result: NIL_UPDATE.dup }
        NIL_UPDATE.dup
      end

      # Version-based availability, which works on gem installs (no .git):
      # FIRST try GET /repos/#{repo}/releases/latest and compare its tag_name
      # (leading 'v' stripped, semver compared numerically) against the
      # installed version — VERSION for dashboard (citri goes through
      # RubyGems in build_info). Both parseable → available = (latest >
      # installed); installed
      # version nil/unparseable → available: nil (never fabricate). If the
      # releases fetch fails (exception, 403/404, no tag_name), FALL BACK to
      # the existing commit-sha comparison via local_head. `latest` is the
      # release tag name when using releases, the remote sha when falling back.
      # Never raises: update_status rescues around this.
      def check_repo_updates(repo, local_kind)
        release = begin
          data = JSON.parse(@http_get.call("https://api.github.com/repos/#{repo}/releases/latest"))
          data.is_a?(Hash) ? data['tag_name'] : nil
        rescue StandardError
          nil
        end
        if release.is_a?(String) && !release.empty?
          latest_v = parse_version(release)
          installed = parse_version(VERSION)
          if latest_v && installed
            return { available: (latest_v <=> installed) == 1, latest: release,
                     checked_at: @wall_clock.call.to_f.round(3) }
          end
        end

        data = JSON.parse(@http_get.call("https://api.github.com/repos/#{repo}/commits?per_page=1"))
        sha = data.is_a?(Array) && data.first.is_a?(Hash) ? data.first['sha'] : nil
        return NIL_UPDATE.dup unless sha.is_a?(String) && !sha.empty?

        local = local_head(local_kind)
        { available: local ? local != sha : nil, latest: sha, checked_at: @wall_clock.call.to_f.round(3) }
      end

      # Parse 'v1.2.3' / '1.2' into [1, 2, 3] / [1, 2]; nil when not semver-ish.
      # Ruby arrays compare element-wise, so zero-padding keeps 1.2 == 1.2.0.
      def parse_version(value)
        parts = value.to_s.strip.sub(/\Av/i, '').split('.')
        return nil if parts.empty? || parts.any? { |p| !p.match?(/\A\d+\z/) }

        parts.map(&:to_i).then { |v| v + [0] * (3 - v.length) }.first(3)
      end

      # Local checkout tip for the dashboard sha comparison: nil when the
      # repo is not a git checkout (a gem install has no commit to compare),
      # so `available` stays nil instead of being fabricated. local_kind is
      # kept for existing test stubs; only :dashboard is used now.
      def local_head(local_kind)
        return nil unless local_kind == :dashboard

        root = File.expand_path('../../..', __dir__)
        return nil unless root && File.directory?(File.join(root, '.git'))

        out, _status = Open3.capture2('git', '-C', root, 'rev-parse', 'HEAD')
        sha = out.to_s.strip
        sha.empty? ? nil : sha
      rescue StandardError
        nil
      end

      # Stdlib Net::HTTP GET of a GitHub API URL. Hardened: https-only, the
      # host must be api.github.com and the path must stay under /repos/<repo>/.
      # Follows up to 3 redirects (301/302/307/308), re-validating the same
      # rules on every hop (renamed repos answer 301). Raises on anything
      # unexpected; callers rescue.
      def github_get(url)
        uri = validate_github_uri(url)
        4.times do
          response = Net::HTTP.start(uri.host, uri.port, use_ssl: true, open_timeout: 5, read_timeout: 5) do |http|
            request = Net::HTTP::Get.new(uri)
            request['accept'] = 'application/vnd.github+json'
            http.request(request)
          end
          return response.body.to_s if response.is_a?(Net::HTTPSuccess)
          if response.is_a?(Net::HTTPRedirection) && response['location']
            uri = validate_github_uri(URI.join(uri, response['location']))
            next
          end
          raise "github responded #{response.code}"
        end
        raise 'too many github redirects'
      end

      def validate_github_uri(url)
        uri = URI.parse(url.to_s)
        raise ArgumentError, 'only https api.github.com URLs allowed' unless uri.is_a?(URI::HTTPS)
        raise ArgumentError, 'host must be api.github.com' unless uri.host == 'api.github.com'
        raise ArgumentError, 'path not under /repos/' unless uri.path.start_with?('/repos/')

        uri
      end

      def int_value(value, default)
        value.is_a?(Integer) ? value : default
      end

      def num_value(value, default)
        (value.is_a?(Numeric) && value.finite?) ? value.to_f : default
      end

      def opt_int(fields, key)
        fields.key?(key) && fields[key].is_a?(Integer) ? fields[key] : nil
      end

      def opt_string(fields, key)
        value = fields[key]
        value.is_a?(String) ? string_value(value, 256) : nil
      end

      def string_value(value, max)
        s = value.encode(Encoding::UTF_8, invalid: :replace, undef: :replace, replace: '')
        s = s.gsub(/[[:cntrl:]]/, '')
        return s if s.bytesize <= max

        s.byteslice(0, max).encode(Encoding::UTF_8, invalid: :replace, undef: :replace, replace: '')
      end
    end
  end
end
