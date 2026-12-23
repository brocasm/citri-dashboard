# frozen_string_literal: true

require 'ipaddr'
require 'rack'
require 'rack/files'

module Citri
  module Dashboard
    # Rack support shared by Middleware (engine side) and Proxy (dashboard
    # side, Wave 2): the Host authority guard and the static /monitor build
    # serving. Moved verbatim from Middleware (Phase 2, 02-PLAN §3.1).
    module RackSupport
      # Host authority guard: loopback names/IPs are always accepted; when
      # allowed_host was configured, exactly those authorities pass too.
      module HostGuard
        FQDN_RE = /\A(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}\z/i

        def init_allowed_hosts(value)
          @allowed_hosts = if value
            entries = value.to_s.split(',', -1)
            raise ArgumentError, "citri-dashboard: allowed_host must not be empty" if value.to_s.strip.empty?
            raise ArgumentError, "citri-dashboard: allowed_host has an empty entry (stray comma) in #{value.inspect}" if entries.any? { |entry| entry.strip.empty? }
            entries.flat_map do |entry|
              raw = entry.strip
              ip = begin
                     raise IPAddr::InvalidAddressError if raw.include?('/') # CIDR is not a host authority
                     IPAddr.new(raw.delete_prefix('[').delete_suffix(']'))
                   rescue IPAddr::InvalidAddressError, ArgumentError
                     nil
                   end
              if ip
                raise ArgumentError, "citri-dashboard: allowed_host must be a specific address, not #{ip}" if ip.to_s == '0.0.0.0' || ip.to_s == '::'
                ip.ipv6? ? ["#{ip}", "[#{ip}]"] : ["#{ip}"]
              elsif raw.match?(FQDN_RE)
                [raw.downcase]
              else
                raise ArgumentError, "citri-dashboard: allowed_host entries must be an IP literal or a DNS name, got #{entry.inspect}"
              end
            end
          end
        end

        # Same rule as Citri::Server.local_authority? (reimplemented locally, no
        # citri dependency): loopback name/IPv6 with an optional valid port, or —
        # when allowed_host was configured — exactly one of the configured
        # authorities (IP literal, IPv6 optionally bracketed, or FQDN; case
        # insensitive) with an optional valid port.
        def local_authority?(value)
          host = value.to_s.b
          return false if host.empty?

          match = /\A(?:([0-9.]+|localhost\.?)|\[([0-9a-f]*:[0-9a-f:.]*)\])(?::([0-9]{1,5}))?\z/i.match(host)
          return true if match && valid_port?(match.captures[2]) && loopback?(match.captures[0] || match.captures[1])
          return false if @allowed_hosts.nil?
          host = host.downcase
          return true if @allowed_hosts.include?(host)

          match = /\A(.*?):([0-9]{1,5})\z/.match(host)
          !match.nil? && match[2].to_i.between?(1, 65535) && @allowed_hosts.include?(match[1])
        end

        def loopback?(host)
          return true if /\Alocalhost\.?\z/i.match?(host)
          IPAddr.new(host).native.loopback?
        rescue IPAddr::InvalidAddressError
          false
        end

        def valid_port?(port)
          port.nil? || port.to_i.between?(1, 65535)
        end
      end

      # Static /monitor serving from the committed build tree. Moved verbatim
      # from Middleware (Phase 2, 02-PLAN §3.1).
      module StaticBuild
        DEFAULT_BUILD_ROOT = File.expand_path('build', __dir__)
        MIME_OVERRIDES = {
          '.webmanifest' => 'application/manifest+json',
          '.mjs' => 'application/javascript',
          '.wasm' => 'application/wasm'
        }.freeze

        def init_static_build(build_root)
          @build_root = build_root
          @files = Rack::Files.new(build_root)
        end

        def monitor(env, path)
          target = path == '/monitor' || path == '/monitor/' ? '/index.html' : path['/monitor'.length..]
          decoded = Rack::Utils.unescape_path(target)
          segments = decoded.split('/')
          # Defense in depth over Rack::Files' own validation: never resolve
          # dot segments or dotfiles below the build root.
          return not_found if segments.any? { |segment| segment == '.' || segment == '..' || segment.start_with?('.') }
          return not_found unless contained_in_build_root?(decoded)
          status, headers, body = @files.call(env.merge('PATH_INFO' => target))
          return [status, headers, body] unless [200, 304].include?(status)
          headers = headers.dup
          headers['x-content-type-options'] = 'nosniff'
          if target.include?('/immutable/')
            headers['cache-control'] = 'public, max-age=31536000, immutable'
          else
            headers['cache-control'] = 'no-cache'
          end
          # Rack::Files answers OPTIONS with no content-type; never crash on nil.
          # 304 must stay header-free of content-type: Rack::Lint forbids it and
          # Rack::Files already returns [304, {}].
          unless status == 304
            mime = MIME_OVERRIDES[File.extname(target)] || headers['content-type'] || 'application/octet-stream'
            headers['content-type'] = mime.start_with?('text/html') ? "#{mime}; charset=utf-8" : mime
          end
          [status, headers, body]
        end

        # Symlink containment: resolve the decoded target and require it to stay
        # inside the realpath of the build root (audit F3).
        def contained_in_build_root?(decoded_path)
          root = File.realpath(@build_root)
          resolved = File.realpath(File.join(@build_root, decoded_path))
          resolved == root || resolved.start_with?("#{root}/")
        rescue Errno::ENOENT, Errno::ENOTDIR, ArgumentError # ArgumentError: decoded null bytes (audit F8)
          false
        end

        def not_found
          message = 'File not found'
          [404, { 'content-type' => 'text/plain' }, ["#{message}\n"]]
        end
      end
    end
  end
end