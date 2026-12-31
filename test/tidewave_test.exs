defmodule TidewaveTest do
  use ExUnit.Case, async: true

  import Plug.Conn
  import Plug.Test

  @moduletag :capture_log

  defmodule Endpoint do
    def struct_url, do: URI.parse("http://localhost:4000")
  end

  defmodule ExampleEndpoint do
    def struct_url, do: URI.parse("http://example.com")
  end

  defmodule NilHostEndpoint do
    def config(:url), do: []
  end

  test "/mcp refuses requests with origin header" do
    # /mcp should refuse any request with origin header
    conn =
      conn(:post, "http://localhost/tidewave/mcp")
      |> put_req_header("origin", "http://localhost:4001")
      |> put_private(:phoenix_endpoint, Endpoint)
      |> Tidewave.call(Tidewave.init([]))

    assert conn.status == 403
  end

  test "/config allows requests with origin header + CORS" do
    # /config should allow any request with origin header
    conn =
      conn(:get, "http://localhost/tidewave/config")
      |> put_req_header("origin", "http://localhost:4001")
      |> put_private(:phoenix_endpoint, Endpoint)
      |> Tidewave.call(Tidewave.init([]))

    assert conn.status == 200
    assert get_resp_header(conn, "access-control-allow-origin") == ["*"]
  end

  test "/ services entrypoint if given" do
    conn =
      conn(:get, "http://localhost/tidewave?entrypoint=foo")
      |> put_private(:phoenix_endpoint, Endpoint)
      |> Tidewave.call(Tidewave.init([]))

    assert conn.status == 200
    assert conn.resp_body =~ "tc.js"
  end

  test "/ (root) allows any origin" do
    # / should allow any origin
    conn =
      conn(:get, "http://localhost/tidewave")
      |> put_req_header("origin", "http://example.com")
      |> Tidewave.call(Tidewave.init([]))

    assert conn.status == 200

    conn =
      conn(:get, "http://localhost/tidewave")
      |> put_req_header("origin", "http://localhost:4000")
      |> Tidewave.call(Tidewave.init([]))

    assert conn.status == 200
  end

  test "allows requests with no origin header" do
    conn =
      conn(:post, "http://localhost/tidewave/mcp")
      |> Tidewave.call(Tidewave.init([]))

    # invalid JSON-RPC message (empty body)
    assert conn.status == 200
    assert conn.resp_body =~ "Could not parse message"
  end

  describe "host check" do
    test "always allows IP addresses and localhost domains" do
      for host <- ["127.0.0.1", "[::1]", "192.168.1.1", "localhost", "admin.localhost"] do
        conn =
          conn(:get, "http://#{host}:4000/tidewave/connect")
          |> put_private(:phoenix_endpoint, Endpoint)
          |> Tidewave.call(Tidewave.init([]))

        assert conn.status == 200, "expected #{host} to be allowed"
      end
    end

    test "allows the phoenix endpoint url host" do
      conn =
        conn(:get, "http://Example.com/tidewave/connect")
        |> put_private(:phoenix_endpoint, ExampleEndpoint)
        |> Tidewave.call(Tidewave.init([]))

      assert conn.status == 200
    end

    test "allows hosts from allowed_origins, ignoring scheme and port" do
      opts = Tidewave.init(allowed_origins: ["https://example.com:9898", "//*.test"])

      for url <- ["http://example.com:4000/tidewave", "http://app.test/tidewave/connect"] do
        conn = conn(:get, url) |> Tidewave.call(opts)
        assert conn.status == 200, "expected #{url} to be allowed"
      end
    end

    test "rejects other hosts on all routes" do
      for {method, path} <- [get: "/", get: "/connect", get: "/config", post: "/mcp"] do
        conn =
          conn(method, "http://evil.com:4000/tidewave#{path}")
          |> put_private(:phoenix_endpoint, Endpoint)
          |> Tidewave.call(Tidewave.init([]))

        assert conn.status == 403
        assert conn.resp_body =~ ~s|allowed_origins: ["//evil.com"]|
      end
    end

    test "rejects other hosts without a phoenix endpoint or allowed origins" do
      for endpoint <- [nil, NilHostEndpoint] do
        conn =
          conn(:get, "http://myapp.test/tidewave/connect")
          |> put_private(:phoenix_endpoint, endpoint)
          |> Tidewave.call(Tidewave.init([]))

        assert conn.status == 403
        assert conn.resp_body =~ ~s|allowed_origins: ["//myapp.test"]|

        conn =
          conn(:get, "http://myapp.test/foo")
          |> put_private(:phoenix_endpoint, endpoint)
          |> Tidewave.call(Tidewave.init([]))
          |> put_resp_content_type("text/html")
          |> send_resp(200, "<html><head></head><body></body></html>")

        assert conn.status == 200
        refute conn.resp_body =~ "tidewave:config"
        assert conn.resp_body =~ "tidewave:error"
      end
    end

    test "only injects the config on allowed hosts" do
      html = "<html><head></head><body></body></html>"

      conn =
        conn(:get, "http://localhost/foo")
        |> put_private(:phoenix_endpoint, Endpoint)
        |> Tidewave.call(Tidewave.init([]))
        |> put_resp_content_type("text/html")
        |> send_resp(200, html)

      assert conn.resp_body =~ "tidewave:config"
      refute conn.resp_body =~ "tidewave:error"

      conn =
        conn(:get, "http://evil.com/foo")
        |> put_private(:phoenix_endpoint, Endpoint)
        |> Tidewave.call(Tidewave.init([]))
        |> put_resp_content_type("text/html")
        |> send_resp(200, html)

      refute conn.resp_body =~ "tidewave:config"
      assert conn.resp_body =~ ~s|<meta name="tidewave:error"|
      assert conn.resp_body =~ "allowed_origins: [&quot;//evil.com&quot;]"
      assert conn.resp_body =~ "/tc/toolbar.js"
    end
  end

  test "validates content type" do
    assert_raise Plug.Conn.WrapperError, ~r/Plug.Parsers.UnsupportedMediaTypeError/, fn ->
      conn(:post, "http://localhost/tidewave/mcp")
      |> put_req_header("content-type", "multipart/form-data")
      |> Tidewave.call(Tidewave.init([]))
    end
  end

  test "does not allow remote connections by default" do
    conn =
      conn(:get, "http://localhost/tidewave")
      |> Map.put(:remote_ip, {192, 168, 1, 1})
      |> Tidewave.call(Tidewave.init([]))

    assert conn.status == 403

    assert conn.resp_body =~
             "For security reasons, Tidewave does not accept remote connections by default."

    conn =
      conn(:get, "http://localhost/tidewave")
      |> Map.put(:remote_ip, {127, 0, 0, 1})
      |> Tidewave.call(Tidewave.init([]))

    assert conn.status == 200

    conn =
      conn(:get, "http://localhost/tidewave")
      |> Map.put(:remote_ip, {192, 168, 1, 1})
      |> Tidewave.call(Tidewave.init(allow_remote_access: true))

    assert conn.status == 200
  end

  test "removes X-Frame-Options headers if set" do
    conn =
      conn(:get, "http://localhost/foo")
      |> Plug.Conn.put_resp_header("x-frame-options", "DENY")
      |> Tidewave.call(Tidewave.init([]))
      |> Plug.Conn.send_resp(200, "foo")

    assert Plug.Conn.get_resp_header(conn, "x-frame-options") == []
  end

  test "silences same-origin diagnostic GET requests" do
    require Logger

    refute ExUnit.CaptureLog.capture_log(fn ->
             conn =
               conn(:get, "http://localhost/foo")
               |> put_req_header("x-tidewave-diagnostic", "true")
               |> put_req_header("sec-fetch-site", "same-origin")
               |> Tidewave.call(Tidewave.init([]))
               |> tap(fn _ -> Logger.error("oops") end)
               |> send_resp(200, "foo")

             assert conn.status == 200
             assert conn.resp_body == "foo"
           end) =~ "oops"
  end

  test "updates CSP header if set (no toolbar)" do
    conn =
      conn(:get, "http://localhost/foo")
      |> Plug.Conn.put_resp_header(
        "content-security-policy",
        "default-src 'self' http://example.com; connect-src 'none'; script-src 'self'; frame-ancestors 'none'"
      )
      |> Tidewave.call(Tidewave.init(toolbar: false))
      |> Plug.Conn.send_resp(200, "foo")

    assert Plug.Conn.get_resp_header(conn, "content-security-policy") == [
             "default-src 'self' http://example.com; connect-src 'none'; script-src 'unsafe-eval' 'self'"
           ]
  end

  test "updates CSP header if set (toolbar)" do
    conn =
      conn(:get, "http://localhost/foo")
      |> Plug.Conn.put_resp_header(
        "content-security-policy",
        "default-src 'self' http://example.com; connect-src 'none'; script-src 'self'; frame-ancestors 'none'"
      )
      |> Tidewave.call(Tidewave.init(toolbar: true))
      |> Plug.Conn.send_resp(200, "foo")

    assert Plug.Conn.get_resp_header(conn, "content-security-policy") == [
             "default-src 'self' http://example.com; connect-src https://tidewave.ai 'none'; script-src https://tidewave.ai 'unsafe-eval' 'self'"
           ]
  end

  test "updates CSP headers with flags and trailing space" do
    conn =
      conn(:get, "http://localhost/foo")
      |> Plug.Conn.put_resp_header(
        "content-security-policy",
        "upgrade-insecure-requests; script-src 'self'; frame-ancestors 'none';   "
      )
      |> Tidewave.call(Tidewave.init([]))
      |> Plug.Conn.send_resp(200, "foo")

    assert Plug.Conn.get_resp_header(conn, "content-security-policy") ==
             ["upgrade-insecure-requests; script-src https://tidewave.ai 'unsafe-eval' 'self'; "]
  end

  describe "/mcp" do
    test "405 when GETing" do
      conn =
        conn(:get, "http://localhost/tidewave/mcp")
        |> Tidewave.call(Tidewave.init([]))

      assert conn.status == 405
    end

    test "404 for .well-known resources lookup" do
      conn =
        conn(:get, "http://localhost/tidewave/mcp/.well-known/openid-configuration")
        |> Tidewave.call(Tidewave.init([]))

      assert conn.status == 404
    end
  end

  describe "/config" do
    test "returns config" do
      conn = conn(:get, "http://localhost/tidewave/config") |> Tidewave.call(Tidewave.init([]))

      assert %{
               "framework_type" => "phoenix",
               "project_name" => "tidewave",
               "team" => %{},
               "tmp_dir" => "tmp",
               "tidewave_version" => _
             } = Jason.decode!(conn.resp_body)
    end
  end

  describe "/upload" do
    test "validates filenames" do
      upload_dir = Path.expand("tmp/tidewave/screenshots")
      valid_filename = "screenshot-123_abc.jpg"

      on_exit(fn ->
        File.rm_rf(Path.expand("tmp/tidewave"))
      end)

      conn = router_upload_conn(valid_filename)

      assert conn.status == 200

      assert Jason.decode!(conn.resp_body) == %{
               "status" => "ok",
               "path" => "tmp/tidewave/screenshots/#{valid_filename}"
             }

      assert File.read!(Path.join(upload_dir, valid_filename)) == valid_jpg()

      assert_raise Plug.Conn.WrapperError,
                   ~r/filename must only contain numbers, letters, hyphens, and underscores: \.\.\/screenshot\.png/,
                   fn ->
                     router_upload_conn("../screenshot.png")
                   end

      assert_raise Plug.Conn.WrapperError,
                   ~r/filename must only contain numbers, letters, hyphens, and underscores: screenshot png\.jpg/,
                   fn ->
                     router_upload_conn("screenshot png.jpg")
                   end

      assert_raise Plug.Conn.WrapperError,
                   ~r/filename must have a valid extension \(\.png, \.jpg, \.jpeg, \.webm\): screenshot\.gif/,
                   fn ->
                     router_upload_conn("screenshot.gif")
                   end
    end

    test "validates file magic bytes" do
      conn = router_upload_conn("screenshot.jpg", "not an image")

      assert conn.status == 400
      assert conn.resp_body == "Bad Request: missing or invalid file parameter"
    end

    test "requires the content type to match the file magic bytes" do
      conn = router_upload_conn("screenshot.png", valid_jpg(), "image/png")

      assert conn.status == 400
      assert conn.resp_body == "Bad Request: missing or invalid file parameter"
    end

    test "does not overwrite an existing upload" do
      tmp_dir =
        Path.join(System.tmp_dir!(), "tidewave-upload-#{System.unique_integer([:positive])}")

      on_exit(fn -> File.rm_rf!(tmp_dir) end)

      first = router_upload_conn("same.jpg", valid_jpg(), "image/jpeg", tmp_dir)
      second_contents = <<0xFF, 0xD8, 0xFF, 0xE0, "JFIF-second", 0xFF, 0xD9>>
      second = router_upload_conn("same.jpg", second_contents, "image/jpeg", tmp_dir)

      assert first.status == 200
      assert second.status == 409
      assert second.resp_body == "Conflict: file already exists"
      assert File.read!(Path.join(tmp_dir, "tidewave/screenshots/same.jpg")) == valid_jpg()
    end
  end

  describe "clear_logs/0" do
    test "clears all captured logs" do
      require Logger

      Logger.info("log before clear")
      logs = Tidewave.MCP.Logger.get_logs(10)
      assert Enum.any?(logs, &String.contains?(&1, "log before clear"))

      assert :ok = Tidewave.clear_logs()

      logs = Tidewave.MCP.Logger.get_logs(10)
      refute Enum.any?(logs, &String.contains?(&1, "log before clear"))
      assert logs == []
    end

    test "allows fresh logs after clearing" do
      require Logger

      Logger.info("old log")
      Tidewave.clear_logs()
      Logger.info("new log")

      logs = Tidewave.MCP.Logger.get_logs(10)
      refute Enum.any?(logs, &String.contains?(&1, "old log"))
      assert Enum.any?(logs, &String.contains?(&1, "new log"))
    end
  end

  defp router_upload_conn(
         filename,
         file_contents \\ valid_jpg(),
         content_type \\ "image/jpeg",
         tmp_dir \\ "tmp"
       ) do
    upload_source = Path.join(System.tmp_dir!(), "tidewave-upload-source")
    File.write!(upload_source, file_contents)

    conn(:post, "http://localhost/upload", %{
      "type" => "screenshot",
      "file" => %Plug.Upload{
        path: upload_source,
        filename: filename,
        content_type: content_type
      }
    })
    |> put_private(:tidewave_config, Tidewave.init(tmp_dir: tmp_dir))
    |> Tidewave.Router.call([])
  end

  defp valid_jpg do
    <<0xFF, 0xD8, 0xFF, 0xE0, "JFIF", 0xFF, 0xD9>>
  end
end
