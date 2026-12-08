require "json"
require "socket"
require "timeout"
require "minitest/autorun"
require_relative "../lib/mailinator_client"

# Transport tests use real local HTTP requests and synthetic credentials.
class ClientRedirectTest < Minitest::Test
  AUTHORIZATION = "test-only-authorization"
  COOKIE = "test-only-cookie=present"

  def test_cross_origin_redirect_does_not_forward_authorization
    with_http_server([{}]) do |destination|
      redirect = { status: 302, location: "#{destination}/destination" }
      with_http_server([redirect]) do |origin, requests|
        response = client_for(origin).request(path: "/redirect", headers: { "Cookie" => COOKIE })

        original_headers = requests.pop.fetch("headers")
        assert_equal AUTHORIZATION, original_headers["authorization"]
        assert_equal COOKIE, original_headers["cookie"]
        assert_nil response.fetch("headers")["authorization"]
        assert_nil response.fetch("headers")["cookie"]
        assert_equal "/destination", response.fetch("target")
      end
    end
  end

  def test_same_origin_redirect_preserves_authorization_and_cookies
    with_http_server([{ status: 302, location: "/destination" }, {}]) do |origin|
      response = client_for(origin).request(path: "/redirect", headers: { "Cookie" => COOKIE })

      assert_equal AUTHORIZATION, response.fetch("headers")["authorization"]
      assert_equal COOKIE, response.fetch("headers")["cookie"]
      assert_equal "/destination", response.fetch("target")
    end
  end

  def test_post_preserves_query_json_body_and_authorization
    with_http_server([{}]) do |origin|
      response = client_for(origin).request(
        method: :post,
        path: "/request",
        query: { limit: 2 },
        body: { message: "dependency test" }
      )

      assert_equal "POST", response.fetch("method")
      assert_equal "/request?limit=2", response.fetch("target")
      assert_equal({ "message" => "dependency test" }, JSON.parse(response.fetch("body")))
      assert_equal AUTHORIZATION, response.fetch("headers")["authorization"]
      assert_equal "application/json", response.fetch("headers")["content-type"]
    end
  end

  private

  def client_for(origin)
    client = MailinatorClient::Client.new(auth_token: AUTHORIZATION)
    client.instance_variable_set(:@url, origin)
    client
  end

  def with_http_server(responses)
    server = TCPServer.new("127.0.0.1", 0)
    requests = Queue.new
    worker = Thread.new do
      responses.each do |response|
        connection = server.accept
        begin
          method, target = connection.gets.split
          headers = {}
          while (line = connection.gets) && line != "\r\n"
            name, value = line.split(":", 2)
            headers[name.downcase] = value.strip
          end
          length = headers.fetch("content-length", "0").to_i
          request = {
            "method" => method,
            "target" => target,
            "headers" => headers,
            "body" => length.zero? ? "" : connection.read(length)
          }
          requests << request
          body = JSON.generate(request)
          status = response.fetch(:status, 200)
          reason = status == 302 ? "Found" : "OK"
          connection.write "HTTP/1.1 #{status} #{reason}\r\n"
          connection.write "Location: #{response[:location]}\r\n" if response[:location]
          connection.write "Content-Type: application/json\r\n"
          connection.write "Content-Length: #{body.bytesize}\r\nConnection: close\r\n\r\n#{body}"
        ensure
          connection.close
        end
      end
    end

    Timeout.timeout(5) do
      yield "http://127.0.0.1:#{server.addr[1]}", requests
      worker.value
    end
  ensure
    worker&.kill
    worker&.join
    server&.close
  end
end
