defmodule Mix.Tasks.Tidewave.ProxyTest do
  use ExUnit.Case, async: false

  @moduletag :capture_log

  defmodule NotFoundPlug do
    def init(opts), do: opts

    def call(conn, _opts) do
      conn
      |> Plug.Conn.put_resp_content_type("text/html")
      |> Plug.Conn.send_resp(404, "<h1>Not found</h1>")
    end
  end

  setup context do
    upstream = Map.get(context, :upstream, {Tidewave, inspect_opts: [base: :hex]})

    start_supervised!(
      {Bandit, plug: upstream, ip: {127, 0, 0, 1}, port: 9101, startup_log: false},
      shutdown: 10
    )

    :ok
  end

  test "proxies MCP requests over stdio" do
    output =
      run_task([
        %{
          "jsonrpc" => "2.0",
          "method" => "initialize",
          "id" => 1,
          "params" => %{"protocolVersion" => "2025-03-26"}
        },
        %{"jsonrpc" => "2.0", "method" => "notifications/initialized"},
        %{
          "jsonrpc" => "2.0",
          "method" => "tools/call",
          "id" => 2,
          "params" => %{
            "name" => "project_eval",
            "arguments" => %{"code" => "255", "port" => 9101}
          }
        },
        %{
          "jsonrpc" => "2.0",
          "method" => "tools/call",
          "id" => 3,
          "params" => %{
            "name" => "project_eval",
            "arguments" => %{"code" => "1 + 1"}
          }
        },
        %{
          "jsonrpc" => "2.0",
          "method" => "tools/call",
          "id" => 4,
          "params" => %{
            "name" => "unknown_tool",
            "arguments" => %{"port" => 9101}
          }
        }
      ])

    assert [initialize, tool_call, missing_port, unknown_tool] = decode_lines(output)

    assert initialize["id"] == 1
    assert initialize["result"]["protocolVersion"] == "2025-03-26"

    assert "browser_eval" in Enum.map(initialize["result"]["tools"], & &1["name"])

    assert Enum.all?(initialize["result"]["tools"], fn tool ->
             tool["inputSchema"]["properties"]["port"] == %{
               "type" => "integer",
               "description" =>
                 "The port of the running Phoenix application related to this worktree"
             } and "port" in tool["inputSchema"]["required"]
           end)

    assert tool_call["id"] == 2
    assert tool_call["result"]["content"] == [%{"type" => "text", "text" => "0xFF"}]

    assert missing_port["id"] == 3

    assert missing_port["error"] == %{
             "code" => -32602,
             "message" => "Invalid port argument for tool"
           }

    assert %{"id" => 4, "error" => %{"code" => -32601}} = unknown_tool
  end

  @tag upstream: NotFoundPlug
  test "reports a non-MCP upstream response and continues reading stdio" do
    output =
      run_task([
        %{
          "jsonrpc" => "2.0",
          "method" => "tools/call",
          "id" => 1,
          "params" => %{
            "name" => "get_logs",
            "arguments" => %{"tail" => 1, "port" => 9101}
          }
        },
        %{"jsonrpc" => "2.0", "method" => "ping", "id" => 2}
      ])

    assert [failure, pong] = decode_lines(output)

    assert %{"jsonrpc" => "2.0", "id" => 1, "error" => %{"code" => -32603, "message" => message}} =
             failure

    assert message =~ "HTTP 404"
    assert message =~ "9101"
    assert pong == %{"jsonrpc" => "2.0", "id" => 2, "result" => %{}}
  end

  test "can exclude browser tools" do
    output =
      run_task(
        [
          %{
            "jsonrpc" => "2.0",
            "method" => "initialize",
            "id" => 1,
            "params" => %{"protocolVersion" => "2025-03-26"}
          }
        ],
        ["--no-browser-tools"]
      )

    assert [initialize] = decode_lines(output)
    refute "browser_eval" in Enum.map(initialize["result"]["tools"], & &1["name"])
  end

  defp run_task(messages, args \\ []) do
    input = Enum.map_join(messages, "\n", &Jason.encode!/1)
    {:ok, stdio} = StringIO.open(input <> "\n")
    original_group_leader = Process.group_leader()
    Process.group_leader(self(), stdio)

    try do
      assert :ok =
               Mix.Task.rerun("tidewave.proxy", ["--no-logger-redirect" | args])

      {_input, output} = StringIO.contents(stdio)
      output
    after
      Process.group_leader(self(), original_group_leader)
      StringIO.close(stdio)
    end
  end

  defp decode_lines(output) do
    output
    |> String.split("\n", trim: true)
    |> Enum.map(&Jason.decode!/1)
  end
end
