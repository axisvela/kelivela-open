require "base64"
require "json"
require "net/http"
require "securerandom"
require "uri"

module Kelivela
  PROTOCOL_VERSION = "0.1.0"

  class APIError < StandardError
    attr_reader :status, :code, :request_id, :operation_id

    def initialize(status, code, message, request_id: "", operation_id: "")
      super("kelivela: #{code}: #{message}")
      @status = status
      @code = code
      @request_id = request_id
      @operation_id = operation_id
    end
  end

  class Client
    def initialize(base_url, token, transport: nil)
      raise ArgumentError, "baseUrl is required" if base_url.to_s.empty?
      raise ArgumentError, "token is required" if token.to_s.empty?
      @base = base_url.sub(%r{/+\z}, "") + "/sandbox/v1"
      @token = token
      @transport = transport || method(:http_transport)
    end

    def info
      request("GET", "/info")
    end

    def create_sandbox(key, body)
      require_key(key)
      request("POST", "/sandboxes", body: body, key: key)
    end

    def get_sandbox(id)
      request("GET", "/sandboxes/#{quote(id)}")
    end

    def attach_sandbox(id)
      request("POST", "/sandboxes/#{quote(id)}/attach")
    end

    def close_sandbox(id, key)
      require_key(key)
      request("POST", "/sandboxes/#{quote(id)}/close", key: key)
    end

    def wait_sandbox(id, timeout, poll: 0.05)
      deadline = monotonic + timeout
      loop do
        value = get_sandbox(id)
        return value if %w[ready closed failed cleanup_unknown].include?(value["state"])
        raise APIError.new(504, "DEADLINE_EXCEEDED", "sandbox #{id} remained #{value['state']}") if monotonic >= deadline
        sleep poll
      end
    end

    def wait_sandbox_closed(id, timeout, poll: 0.05)
      deadline = monotonic + timeout
      loop do
        value = get_sandbox(id)
        return value if %w[closed failed cleanup_unknown].include?(value["state"])
        raise APIError.new(504, "DEADLINE_EXCEEDED", "sandbox #{id} remained #{value['state']}") if monotonic >= deadline
        sleep poll
      end
    end

    def write_file(id, path, data, expected_version: "")
      body = { "contentBase64" => Base64.strict_encode64(data) }
      body["expectedVersion"] = expected_version unless expected_version.empty?
      request("PUT", "/sandboxes/#{quote(id)}/files?path=#{quote(path)}", body: body)
    end

    def read_file(id, path)
      value = request("GET", "/sandboxes/#{quote(id)}/files?path=#{quote(path)}")
      [Base64.strict_decode64(value["contentBase64"].to_s), value]
    end

    def list_entries(id, path = "")
      value = request("GET", "/sandboxes/#{quote(id)}/entries?path=#{quote(path)}")
      value["entries"] || []
    end

    def delete_file(id, path, recursive: false)
      suffix = recursive ? "&recursive=true" : ""
      request("DELETE", "/sandboxes/#{quote(id)}/files?path=#{quote(path)}#{suffix}")
      nil
    end

    def submit_operation(id, key, body)
      require_key(key)
      request("POST", "/sandboxes/#{quote(id)}/operations", body: body, key: key)
    end

    def get_operation(id)
      request("GET", "/operations/#{quote(id)}")
    end

    def cancel_operation(id, key)
      require_key(key)
      request("POST", "/operations/#{quote(id)}/cancel", key: key)
    end

    def wait_operation(id, timeout, poll: 0.05)
      deadline = monotonic + timeout
      loop do
        value = get_operation(id)
        return value if %w[succeeded failed canceled outcome_unknown].include?(value["state"])
        raise APIError.new(504, "DEADLINE_EXCEEDED", "operation #{id} remained #{value['state']}") if monotonic >= deadline
        sleep poll
      end
    end

    private

    def request(method, path, body: nil, key: "")
      uri = URI.parse(@base + path)
      headers = { "Authorization" => "Bearer #{@token}" }
      headers["Idempotency-Key"] = key unless key.to_s.empty?
      payload = nil
      unless body.nil?
        headers["Content-Type"] = "application/json"
        payload = JSON.generate(body)
      end
      status, text = @transport.call(method, uri.to_s, headers, payload)
      unless status.between?(200, 299)
        raise error(status, text)
      end
      return {} if text.to_s.strip.empty?
      JSON.parse(text)
    rescue JSON::ParserError
      raise APIError.new(502, "UNAVAILABLE", "invalid JSON response")
    end

    def error(status, text)
      detail = JSON.parse(text.to_s)["error"] rescue nil
      if detail.is_a?(Hash)
        APIError.new(status, detail["code"] || "UNAVAILABLE", detail["message"].to_s,
          request_id: detail["requestId"].to_s,
          operation_id: detail["operationId"].to_s)
      else
        APIError.new(status, "UNAVAILABLE", "unexpected status #{status}")
      end
    end

    def http_transport(method, url, headers, body)
      uri = URI.parse(url)
      request = Net::HTTP.const_get(method.capitalize).new(uri)
      headers.each { |name, value| request[name] = value }
      request.body = body if body
      response = Net::HTTP.start(uri.host, uri.port, use_ssl: uri.scheme == "https",
        open_timeout: 10, read_timeout: 30) { |http| http.request(request) }
      [response.code.to_i, response.body.to_s]
    end

    def require_key(key)
      raise ArgumentError, "idempotencyKey is required" if key.to_s.empty?
    end

    def quote(value)
      URI.encode_www_form_component(value)
    end

    def monotonic
      Process.clock_gettime(Process::CLOCK_MONOTONIC)
    end
  end
end
