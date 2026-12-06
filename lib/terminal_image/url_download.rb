# frozen_string_literal: true

require 'net/http'
require 'timeout'
require 'uri'

module TerminalImage
  module URLDownload
    MAX_BYTES = 10 * 1024 * 1024
    MAX_REDIRECTS = 64
    REDIRECT_CODES = %w[301 302 303 307 308].freeze

    module DeadlineRead
      attr_writer :download_deadline

      def read(...)
        # Net::HTTP may try to read the chunk terminator after a failed body read.
        now = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        raise Timeout::Error, 'execution expired' if now >= @download_deadline

        super
      end
    end
    private_constant :DeadlineRead

    class HTTP < Net::HTTP
      attr_writer :download_deadline

      private

      def on_connect
        super
        @socket.extend(DeadlineRead)
        @socket.download_deadline = @download_deadline
      end
    end
    private_constant :HTTP

    class << self
      def write(url, file, timeout:)
        validate_timeout(timeout)
        deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + timeout
        Timeout.timeout(timeout, Timeout::Error) { download(url, file, deadline) }
      end

      private

      def validate_timeout(seconds)
        return if seconds.is_a?(Numeric) && seconds.real? && seconds.finite? && seconds.positive?

        raise ArgumentError, 'download_timeout must be a finite positive number of seconds'
      end

      def download(url, file, deadline)
        uri = parse_image_uri(url)
        visited = Set.new
        loop do
          validate_uri(uri)
          raise ArgumentError, 'HTTP redirect loop' unless visited.add?(uri)

          response = receive(uri, file, deadline)
          return if response.is_a?(Net::HTTPSuccess)

          uri = redirect_uri(uri, response, visited.size)
        end
      end

      def parse_image_uri(url)
        URI.parse(url)
      rescue URI::Error => e
        raise e.class, 'Invalid image URL', cause: nil
      end

      def validate_uri(uri)
        return if uri.is_a?(URI::HTTP) && uri.hostname && !uri.userinfo

        raise ArgumentError, 'Expected an HTTP or HTTPS URL without userinfo'
      end

      def receive(uri, file, deadline)
        options = { use_ssl: uri.is_a?(URI::HTTPS), max_retries: 0, download_deadline: deadline }
        HTTP.start(uri.hostname, uri.port, *proxy_arguments(uri), **options) do |http|
          request = Net::HTTP::Get.new(uri.request_uri, 'Accept-Encoding' => 'identity')
          http.request(request) do |response|
            raise IOError, 'Image download returned HTTP 206 Partial Content' if response.is_a?(Net::HTTPPartialContent)

            write_body(response, file, http)
          end
        end
      end

      def proxy_arguments(uri)
        proxy = uri.find_proxy
        return [nil] unless proxy
        raise ArgumentError, 'Expected an HTTP proxy URL' unless proxy.instance_of?(URI::HTTP)

        user, password = [proxy.user, proxy.password].map { |value| URI.decode_uri_component(value) unless value.nil? }
        [proxy.hostname, proxy.port, user, password]
      end

      def write_body(response, file, http)
        expected_bytes = response.content_length
        check_size(expected_bytes.to_i)
        successful = response.is_a?(Net::HTTPSuccess)
        bytes = 0
        read_chunks(response, http) do |chunk|
          bytes += chunk.bytesize
          check_size(bytes)
          file.write(chunk) if successful
        end
        check_complete_body(response, bytes, expected_bytes)
      end

      def check_complete_body(response, bytes, expected_bytes)
        return unless expected_bytes && bytes < expected_bytes
        return if response.chunked? || !response.class.body_permitted?

        raise EOFError, "Incomplete image download: received #{bytes} of #{expected_bytes} bytes"
      end

      def read_chunks(response, http)
        size_error = nil
        response.read_body do |chunk|
          yield chunk
        rescue ImageTooLarge => e
          size_error = e
          http.finish
          raise
        end
      ensure
        # Net::HTTP can read the chunk terminator while unwinding the body callback.
        raise size_error, cause: nil if size_error
      end

      def check_size(bytes)
        return if bytes <= MAX_BYTES

        raise ImageTooLarge, "Image download exceeds the #{MAX_BYTES}-byte limit"
      end

      def redirect_uri(uri, response, redirect_count)
        response.value unless REDIRECT_CODES.include?(response.code) && response['location']
        raise ArgumentError, 'Too many HTTP redirects' if redirect_count > MAX_REDIRECTS

        target = uri + response['location']
        return target unless uri.scheme == 'https' && target.scheme == 'http'

        raise ArgumentError, 'HTTPS to HTTP redirect is forbidden'
      rescue URI::Error => e
        raise e.class, 'Invalid HTTP redirect target', cause: nil
      end
    end
  end
end
