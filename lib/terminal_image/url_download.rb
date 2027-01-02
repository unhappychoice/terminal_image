# frozen_string_literal: true

require 'net/http'
require 'timeout'
require 'uri'

module TerminalImage
  module URLDownload
    MAX_BYTES = 10 * 1024 * 1024
    MAX_REDIRECTS = 64
    REDIRECT_CODES = %w[301 302 303 307 308].freeze
    # Keep the interval representable even with signed 32-bit timer seconds.
    MAX_TIMEOUT = (2**31) - 1

    ResponsePlan = Data.define(:disposition, :uri, :connection)
    BodyBudget = Struct.new(:file, :remaining)

    class HTTP < Net::HTTP
      MAX_CHUNK_FRAMING_BYTES = MAX_BYTES
      private_constant :MAX_CHUNK_FRAMING_BYTES

      attr_writer :download_deadline

      def get_image(path, reused:)
        request(Net::HTTP::Get.new(path, 'Accept-Encoding' => 'identity')) do |response|
          reused = false
          with_chunk_framing(response) { yield response }
        end
      rescue EOFError, Errno::ECONNRESET, Errno::EPIPE
        # A keep-alive socket can close between Net::HTTP's EOF check and the request.
        raise unless reused

        reused = false
        retry
      end

      module BoundedRead
        attr_writer :download_deadline, :chunk_framing_remaining

        def read(...)
          # Net::HTTP may try to read the chunk terminator after a failed body read.
          now = Process.clock_gettime(Process::CLOCK_MONOTONIC)
          raise Timeout::Error, 'execution expired' if now >= @download_deadline

          super
        end

        # During a chunked body, Net::HTTP uses readuntil for chunk-size and trailer lines.
        def readuntil(terminator, *, limit: nil)
          return super unless @chunk_framing_remaining

          reject_chunk_framing unless @chunk_framing_remaining.positive?
          line = super(terminator, *, limit: [limit, @chunk_framing_remaining].compact.min)
          @chunk_framing_remaining -= line.bytesize
          line
        rescue Net::ReadLimitExceeded
          raise if !@chunk_framing_remaining || (limit && limit < @chunk_framing_remaining)

          reject_chunk_framing
        end

        private

        def reject_chunk_framing
          close
          raise ImageTooLarge, "HTTP chunk framing exceeds the #{MAX_CHUNK_FRAMING_BYTES}-byte limit"
        end
      end
      private_constant :BoundedRead

      private

      def with_chunk_framing(response)
        @socket&.chunk_framing_remaining = MAX_CHUNK_FRAMING_BYTES if response.chunked?
        yield
      ensure
        @socket&.chunk_framing_remaining = nil
      end

      def connect
        remaining = @download_deadline - Process.clock_gettime(Process::CLOCK_MONOTONIC)
        raise Timeout::Error, 'execution expired' unless remaining.positive?

        self.open_timeout = self.read_timeout = self.write_timeout = remaining
        super
      end

      def on_connect
        super
        @socket.extend(BoundedRead)
        @socket.download_deadline = @download_deadline
      end
    end

    module ImageURI
      TCP_PORTS = (1..65_535)

      private

      def parse_image_uri(url)
        URI.parse(url)
      rescue URI::Error => e
        raise e.class, 'Invalid image URL', cause: nil
      end

      def redirect_plan(uri, redirect, visited, connection)
        target = redirect_uri(uri, redirect, visited.size)
        target_connection = redirect_connection(target, visited)
        reusable = target_connection == connection && !redirect.connection_close?
        ResponsePlan.new(reusable ? :drain : :skip, target, target_connection)
      end

      def redirect_uri(uri, response, redirect_count)
        raise ArgumentError, 'Too many HTTP redirects' if redirect_count > MAX_REDIRECTS

        target = uri + response['location']
        return target unless uri.scheme == 'https' && target.scheme == 'http'

        raise ArgumentError, 'HTTPS to HTTP redirect is forbidden'
      rescue URI::Error => e
        raise e.class, 'Invalid HTTP redirect target', cause: nil
      end

      def required_hostname(uri)
        hostname = uri.hostname
        raise ArgumentError, 'Missing HTTP hostname' if hostname.to_s.empty?

        hostname
      end

      def redirect_connection(uri, visited)
        raise ArgumentError, 'Expected an HTTP or HTTPS URL without userinfo' unless
          uri.is_a?(URI::HTTP) && !uri.userinfo

        host = required_hostname(uri).downcase
        port = uri.port
        raise ArgumentError, 'Invalid HTTP port' unless TCP_PORTS.cover?(port)
        raise ArgumentError, 'HTTP redirect loop' unless visited.add?([uri.scheme, host, port, uri.request_uri])

        [host, port, proxy_arguments(uri), uri.is_a?(URI::HTTPS)]
      end

      def proxy_arguments(uri)
        return [nil] unless (proxy = uri.find_proxy)
        raise ArgumentError, 'Expected an HTTP proxy URL' unless proxy.instance_of?(URI::HTTP)
        raise ArgumentError, 'Invalid HTTP proxy port' unless TCP_PORTS.cover?(proxy.port)

        user, password = [proxy.user, proxy.password].map { |value| URI.decode_uri_component(value) unless value.nil? }
        [required_hostname(proxy), proxy.port, user, password]
      rescue URI::Error
        raise ArgumentError, 'Invalid HTTP proxy URL', cause: nil
      end
    end
    private_constant :MAX_TIMEOUT, :ResponsePlan, :BodyBudget, :HTTP, :ImageURI
    extend ImageURI

    class << self
      def write(url, file, timeout:)
        validate_timeout(timeout)
        deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + timeout
        Timeout.timeout(timeout, Timeout::Error) { download(url, file, deadline) }
      end

      private

      def validate_timeout(seconds)
        return if seconds.is_a?(Numeric) && seconds.real? && seconds.finite? && seconds.positive? &&
                  seconds <= MAX_TIMEOUT

        raise ArgumentError, "download_timeout must be a finite positive number of seconds up to #{MAX_TIMEOUT}"
      end

      def download(url, file, deadline)
        uri = parse_image_uri(url)
        visited = Set.new
        connection = redirect_connection(uri, visited)
        budget = BodyBudget.new(file, MAX_BYTES)
        uri, connection = download_session(uri, connection, budget, deadline, visited) while uri
      end

      def download_session(uri, connection, budget, deadline, visited)
        host, port, proxy, ssl = connection
        HTTP.start(host, port, *proxy, use_ssl: ssl, max_retries: 0, download_deadline: deadline) do |http|
          follow_redirects(uri, connection, budget, visited, http)
        end
      end

      def follow_redirects(uri, connection, budget, visited, http)
        reused = false
        loop do
          plan = receive(uri, budget, http, reused: reused) do |redirect|
            redirect_plan(uri, redirect, visited, connection)
          end
          return if plan.disposition == :save
          return [plan.uri, plan.connection] if plan.disposition == :skip

          uri = plan.uri
          reused = true
        end
      end

      def receive(uri, budget, http, reused:, &redirect)
        plan = nil
        http.get_image(uri.request_uri, reused: reused) do |response|
          expected_bytes = checked_content_length(response)
          plan = response_plan(response, &redirect)
          # Exit the request block early to prevent Net::HTTP's automatic body read.
          return plan if plan.disposition == :skip

          check_size(expected_bytes.to_i, budget.remaining)
          consume_body(response, budget, http, expected_bytes, plan.disposition)
        end
        plan
      end

      def checked_content_length(response)
        raise IOError, 'Image download returned HTTP 206 Partial Content' if response.is_a?(Net::HTTPPartialContent)

        response.content_length.tap { |length| check_size(length.to_i) }
      end

      def response_plan(response)
        return yield response if REDIRECT_CODES.include?(response.code) && response['location']

        response.value
        ResponsePlan.new(:save, nil, nil)
      end

      def consume_body(response, budget, http, expected_bytes, disposition)
        bytes = 0
        read_chunks(response, http) do |chunk|
          size = chunk.bytesize
          check_size(size, budget.remaining)
          budget.remaining -= size
          bytes += size
          budget.file.write(chunk) if disposition == :save
        end
        check_complete_body(response, bytes, expected_bytes)
      end

      def check_complete_body(response, bytes, expected_bytes)
        return unless expected_bytes && bytes < expected_bytes && !response.chunked? && response.class.body_permitted?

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

      def check_size(bytes, limit = MAX_BYTES)
        raise ImageTooLarge, "Image download exceeds the #{MAX_BYTES}-byte limit" if bytes > limit
      end
    end
  end
end
