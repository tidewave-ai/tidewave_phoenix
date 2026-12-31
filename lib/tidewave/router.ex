defmodule Tidewave.Router do
  @moduledoc false

  use Plug.Router

  import Plug.Conn
  alias Tidewave.MCP

  plug(:match)
  plug(:check_remote_ip)
  plug(:check_host)
  plug(:check_origin)
  plug(:dispatch)

  @allowed_upload_types ["screenshot", "recording"]

  get "/" do
    conn
    |> put_resp_content_type("text/html")
    |> send_resp(200, entrypoint_html())
    |> halt()
  end

  get "/connect" do
    conn
    |> put_resp_content_type("text/html")
    |> put_resp_header("content-security-policy", "base-uri 'self'; frame-ancestors 'self';")
    |> send_resp(200, control_html(conn))
    |> halt()
  end

  get "/config" do
    conn
    |> put_resp_content_type("application/json")
    |> put_resp_header("access-control-allow-origin", "*")
    |> send_resp(200, Jason.encode_to_iodata!(Tidewave.tidewave_config(conn)))
    |> halt()
  end

  get "/mcp" do
    Logger.metadata(tidewave_mcp: true)

    # For GET requests, return 405 Method Not Allowed
    # (Tidewave doesn't need to support SSE streaming)
    conn
    |> send_resp(405, "Method Not Allowed")
    |> halt()
  end

  post "/mcp" do
    Logger.metadata(tidewave_mcp: true)

    opts =
      Plug.Parsers.init(
        parsers: [:json],
        pass: [],
        json_decoder: Jason
      )

    conn
    |> Plug.Parsers.call(opts)
    |> MCP.HTTP.run()
    |> halt()
  end

  post "/upload" do
    Logger.metadata(tidewave_mcp: true)

    opts =
      Plug.Parsers.init(
        parsers: [:multipart],
        pass: [],
        length: 200_000_000
      )

    conn
    |> Plug.Parsers.call(opts)
    |> handle_upload()
    |> halt()
  end

  get "/ws" do
    conn
    |> WebSockAdapter.upgrade(Tidewave.ControlSocket, %{}, timeout: 60_000)
    |> halt()
  end

  match "/*_ignored" do
    # Return 404 for /.well-known resources lookup and similar
    Logger.metadata(tidewave_mcp: true)

    conn
    |> send_resp(404, "Not Found")
    |> halt()
  end

  defp check_remote_ip(conn, _opts) do
    cond do
      is_local?(conn.remote_ip) ->
        conn

      conn.private.tidewave_config.allow_remote_access ->
        conn

      true ->
        log_and_send_403(conn, """
        For security reasons, Tidewave does not accept remote connections by default.

        If you really want to allow remote connections, configure the `allow_remote_access: true` option. If you enable this, ensure you have an authentication proxy in front of your app.
        """)
    end
  end

  defp is_local?({127, 0, 0, _}), do: true
  defp is_local?({0, 0, 0, 0, 0, 0, 0, 1}), do: true
  # ipv4 mapped ipv6 address ::ffff:127.0.0.1
  defp is_local?({0, 0, 0, 0, 0, 65535, 32512, 1}), do: true
  defp is_local?(_), do: false

  # Validating the Host header protects against DNS rebinding attacks,
  # where a malicious domain resolves to 127.0.0.1 and accesses Tidewave
  # as if it were the same origin. Requests to Tidewave do not always carry
  # an Origin header (for example, navigating to the HTML pages), so we need
  # to validate the Host as well.
  defp check_host(conn, _opts) do
    if allowed_host?(conn) do
      conn
    else
      log_and_send_403(conn, """
      For security reasons, Tidewave only accepts requests to the same host your web app is running on.

      If you really want to allow this host, configure the `allowed_origins: [#{inspect("//" <> conn.host)}]` option.
      """)
    end
  end

  @doc false
  def allowed_host?(conn) do
    host = conn.host |> String.downcase() |> String.trim_leading("[") |> String.trim_trailing("]")

    # IP addresses cannot be rebound and localhost domains are resolved
    # to the loopback address by browsers, so they are always allowed.
    # We only compare hosts, as ports are not relevant to DNS rebinding.
    match?({:ok, _}, :inet.parse_strict_address(String.to_charlist(host))) or
      compare_host?(host, "*.localhost") or
      Enum.any?(allowed_hosts(conn), &compare_host?(host, &1))
  end

  defp check_origin(conn, _opts) do
    case {conn.path_info, get_req_header(conn, "origin")} do
      # No origin header is always allowed
      {_, []} ->
        conn

      # GET / allows any origin
      {[], _} ->
        conn

      # /config contains metadata for discovery and it is safe to allow any origin
      {[no_check_origin], _} when no_check_origin in ["config"] ->
        conn

      # /ws and /upload are acessed from the web app and must have origins
      {[check_origin], [origin]} when check_origin in ["ws", "upload"] ->
        if valid_origin?(conn, URI.parse(origin)) do
          conn
        else
          log_and_send_403(conn, """
          For security reasons, Tidewave only accepts requests from the same host your web app is running on.

          If you really want to allow this origin, configure the `allowed_origins: [#{inspect(origin)}]` option.
          """)
        end

      # /mcp and everything else fails if origin header is set
      {_, _} ->
        log_and_send_403(conn, """
        For security reasons, Tidewave does not accept requests with an origin header for this endpoint.
        """)
    end
  end

  defp valid_origin?(conn, origin) do
    Enum.any?(allowed_origins(conn), &allowed_origin?(origin, &1))
  end

  defp allowed_hosts(conn) do
    Enum.map(allowed_origins(conn), & &1.host)
  end

  # When no origins are configured, we allow the host of the Phoenix endpoint.
  # If no host can be derived, only IP addresses and localhost are allowed.
  defp allowed_origins(conn) do
    case conn.private.tidewave_config do
      %{allowed_origins: [_ | _] = allowed_origins} ->
        allowed_origins

      %{phoenix_endpoint: endpoint} when not is_nil(endpoint) ->
        if host = host_from_endpoint(endpoint), do: [%URI{host: host}], else: []

      _ ->
        []
    end
  end

  defp host_from_endpoint(endpoint) do
    host =
      cond do
        function_exported?(endpoint, :struct_url, 0) -> endpoint.struct_url().host
        function_exported?(endpoint, :config, 1) -> endpoint.config(:url)[:host]
        true -> nil
      end

    host && String.downcase(host)
  end

  defp allowed_origin?(origin, allowed) do
    origin.host != nil and
      compare?(origin.scheme, allowed.scheme) and
      compare?(origin.port, allowed.port) and
      compare_host?(origin.host, allowed.host)
  end

  defp compare?(request_val, allowed_val) do
    is_nil(allowed_val) or request_val == allowed_val
  end

  defp compare_host?(request_host, "*." <> allowed_host),
    do: request_host == allowed_host or String.ends_with?(request_host, "." <> allowed_host)

  defp compare_host?(request_host, allowed_host),
    do: request_host == allowed_host

  defp log_and_send_403(conn, message) do
    require Logger
    Logger.warning(message)

    conn
    |> send_resp(403, message)
    |> halt()
  end

  defp entrypoint_html do
    client_url = Application.get_env(:tidewave, :client_url, "https://tidewave.ai")

    """
    <!DOCTYPE html>
    <html>
      <head>
        <meta charset="UTF-8" />
        <meta name="viewport" content="width=device-width, initial-scale=1.0" />
        <script type="module" src="#{client_url}/tc/tc.js"></script>
      </head>
      <body></body>
    </html>
    """
  end

  defp control_html(conn) do
    client_url = Application.get_env(:tidewave, :client_url, "https://tidewave.ai")

    """
    <!DOCTYPE html>
    <html>
      <head>
        <meta charset="UTF-8" />
        <meta name="viewport" content="width=device-width, initial-scale=1.0" />
        <meta name="tidewave:config" content="#{Tidewave.tidewave_config_meta(conn) |> Jason.encode!() |> Plug.HTML.html_escape()}" />
        <script type="module" src="#{client_url}/tc/control.js"></script>
      </head>
      <body></body>
    </html>
    """
  end

  defp handle_upload(conn) do
    with %{"type" => type, "file" => %Plug.Upload{} = upload}
         when type in @allowed_upload_types <- conn.body_params,
         true <- is_allowed_content_type?(upload) do
      tmp_dir = conn.private.tidewave_config.tmp_dir
      create_upload_dir!(tmp_dir, type)
      dest = upload_path(tmp_dir, type, upload.filename)

      case copy_upload_exclusive(upload.path, dest) do
        :ok ->
          conn
          |> put_resp_content_type("application/json")
          |> send_resp(
            200,
            Jason.encode_to_iodata!(%{status: "ok", path: dest})
          )

        {:error, :already_exists} ->
          send_resp(conn, 409, "Conflict: file already exists")
      end
    else
      _ ->
        conn
        |> send_resp(400, "Bad Request: missing or invalid file parameter")
    end
  end

  defp create_upload_dir!(tmp_dir, type) do
    File.mkdir_p!(upload_dir(tmp_dir, type))
  end

  defp upload_dir(tmp_dir, type) do
    tmp_dir
    |> Path.join("tidewave")
    |> Path.join(folder_for_type(type))
  end

  defp upload_path(tmp_dir, type, filename) do
    ext = filename |> Path.extname() |> String.downcase()

    cond do
      not String.match?(filename, ~r/^[A-Za-z0-9_.-]+$/) ->
        raise "filename must only contain numbers, letters, hyphens, and underscores: #{filename}"

      ext not in [".png", ".jpg", ".jpeg", ".webm"] ->
        raise "filename must have a valid extension (.png, .jpg, .jpeg, .webm): #{filename}"

      true ->
        Path.join(upload_dir(tmp_dir, type), filename)
    end
  end

  defp folder_for_type("screenshot"), do: "screenshots"
  defp folder_for_type("recording"), do: "recordings"

  defp copy_upload_exclusive(source, destination) do
    case File.open(destination, [:write, :exclusive, :binary]) do
      {:ok, destination_io} ->
        try do
          case File.open(source, [:read, :binary]) do
            {:ok, source_io} ->
              try do
                case copy_upload_data(source_io, destination_io) do
                  :ok ->
                    :ok

                  {:error, reason} ->
                    raise File.Error, reason: reason, action: "copy", path: source
                end
              after
                File.close(source_io)
              end

            {:error, reason} ->
              raise File.Error, reason: reason, action: "open", path: source
          end
        rescue
          exception ->
            File.rm(destination)
            reraise exception, __STACKTRACE__
        after
          File.close(destination_io)
        end

      {:error, :eexist} ->
        {:error, :already_exists}

      {:error, reason} ->
        raise File.Error, reason: reason, action: "open", path: destination
    end
  end

  defp copy_upload_data(source_io, destination_io) do
    case IO.binread(source_io, 64 * 1024) do
      :eof ->
        :ok

      {:error, reason} ->
        {:error, reason}

      data ->
        case IO.binwrite(destination_io, data) do
          :ok -> copy_upload_data(source_io, destination_io)
          {:error, reason} -> {:error, reason}
        end
    end
  end

  defp is_allowed_content_type?(%Plug.Upload{content_type: content_type, path: path})
       when is_binary(content_type) do
    # video/webm;codecs=vp9 -> we are only interested in video/webm
    [ct | _] = String.split(content_type, ";")

    with expected_type when not is_nil(expected_type) <- expected_magic_type(ct),
         {:ok, file} <- File.open(path, [:binary, :raw]) do
      try do
        magic_bytes = IO.binread(file, 128)
        Tidewave.MagicBytes.type(magic_bytes) == expected_type
      after
        File.close(file)
      end
    else
      _ -> false
    end
  end

  defp is_allowed_content_type?(_), do: false

  defp expected_magic_type("image/png"), do: :png
  defp expected_magic_type("image/jpeg"), do: :jpg
  defp expected_magic_type("video/webm"), do: :webm
  defp expected_magic_type(_), do: nil
end
