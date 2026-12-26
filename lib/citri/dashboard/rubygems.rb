# frozen_string_literal: true

require 'net/http'
require 'uri'

module Citri
  module Dashboard
    # Stdlib Net::HTTP client for rubygems.org (info-update-release Task C).
    # Hardened: https-only, exact host rubygems.org, two exact path allowlists
    # (API metadata + versioned .gem download), no query, <= 3 redirects
    # re-validated on every hop, 5 s open/read timeouts, optional byte cap.
    # Raises ArgumentError for rejected URLs and RuntimeError for transport /
    # redirect problems; callers rescue. Shared by Recorder#rubygems_get and
    # the Updater (delegation keeps one hardened client).
    module RubyGems
      MAX_REDIRECTS = 3
      API_PATH = %r{\A/api/v1/gems/[A-Za-z0-9][A-Za-z0-9._-]*\.json\z}
      GEM_PATH = %r{\A/gems/[A-Za-z0-9][A-Za-z0-9._-]*-[0-9][0-9A-Za-z.-]*\.gem\z}

      def self.validate_uri(url)
        uri = URI.parse(url.to_s)
        raise ArgumentError, 'only https rubygems.org URLs allowed' unless uri.is_a?(URI::HTTPS)
        raise ArgumentError, 'host must be rubygems.org' unless uri.host == 'rubygems.org'
        unless (uri.path.match?(API_PATH) || uri.path.match?(GEM_PATH)) && uri.query.nil?
          raise ArgumentError, 'path not a rubygems gem metadata endpoint'
        end

        uri
      end

      def self.get(url, max_bytes: nil)
        uri = validate_uri(url)
        (MAX_REDIRECTS + 1).times do
          response = Net::HTTP.start(uri.host, uri.port, use_ssl: true, open_timeout: 5, read_timeout: 5) do |http|
            request = Net::HTTP::Get.new(uri)
            request['accept'] = 'application/json'
            http.request(request)
          end
          if response.is_a?(Net::HTTPSuccess)
            body = response.body.to_s
            raise 'rubygems response too large' if max_bytes && body.bytesize > max_bytes

            return body
          end
          if response.is_a?(Net::HTTPRedirection) && response['location']
            uri = validate_uri(URI.join(uri, response['location']))
            next
          end
          raise "rubygems responded #{response.code}"
        end
        raise 'too many rubygems redirects'
      end
    end
  end
end
