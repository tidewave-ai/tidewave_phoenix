defmodule Tidewave.MCP do
  @moduledoc false

  use Supervisor
  require Logger

  alias Tidewave.MCP

  def start_link(init_arg) do
    Supervisor.start_link(__MODULE__, init_arg, name: __MODULE__)
  end

  @impl true
  def init(_init_arg) do
    maybe_silence_logs()
    add_logger_backend()
    init_config()

    MCP.Handler.init_tools()

    children = [
      {Registry, name: Tidewave.BrowserSessions, keys: :unique},
      Tidewave.MCP.Logger,
      Tidewave.MCP.StandardError
    ]

    Supervisor.init(children, strategy: :one_for_one)
  end

  @doc """
  Returns the working directory.
  """
  # TC relies on this function for FS operations. Don't remove!
  def root, do: Application.fetch_env!(:tidewave, :root)

  @doc """
  Returns the project name.
  """
  def project_name, do: Application.fetch_env!(:tidewave, :project_name)

  @doc """
  Returns a map of dependency names to their paths.
  """
  def deps_paths, do: Application.fetch_env!(:tidewave, :deps_paths)

  @doc """
  Returns the apps of the current project, which are the child apps in an umbrella.

  Computed once on boot, because the code reloader temporarily changes the
  current Mix project while compiling path dependencies.
  """
  def project_apps, do: Application.fetch_env!(:tidewave, :project_apps)

  defp maybe_silence_logs do
    if Application.get_env(:tidewave, :debug) do
      :ok
    else
      Logger.put_module_level(MCP.Connection, :none)
      Logger.put_module_level(MCP.Handler, :none)
    end
  end

  defp add_logger_backend() do
    :ok =
      :logger.add_handler(
        MCP.Logger,
        MCP.Logger,
        %{formatter: Logger.default_formatter(colors: [enabled: false])}
      )
  end

  defp init_config() do
    if Application.get_env(:tidewave, :root) == nil do
      Application.put_env(:tidewave, :root, File.cwd!())
    end

    if System.find_executable("git") &&
         match?({_, 0}, System.cmd("git", ["rev-parse", "--show-toplevel"])) do
      :ok
    else
      Logger.warning(
        "Some Tidewave tools are only available for codebases using `git`. " <>
          "Make sure `git` is installed and run `git init` before continuing"
      )
    end

    if Application.get_env(:tidewave, :project_name) == nil do
      if module = Mix.Project.get() do
        project_name = module |> Module.split() |> hd() |> Macro.underscore()
        Application.put_env(:tidewave, :project_name, project_name)
      else
        raise """
        tidewave could not determine the current project, please specify a name in your config.exs:

            config :tidewave, :project_name, "my_project"
        """
      end
    end

    Application.put_env(:tidewave, :deps_paths, load_deps_paths())
    Application.put_env(:tidewave, :project_apps, load_project_apps())
  end

  defp load_deps_paths() do
    if mix_started?(), do: Mix.Project.deps_paths(), else: %{}
  end

  # This is the same code ecto uses to find repos for tasks like mix ecto.migrate
  # https://github.com/elixir-ecto/ecto/blob/cd0f70b4cdd949767ea7cbe7d635e70917384b38/lib/mix/ecto.ex#L24-L52
  defp load_project_apps() do
    cond do
      not mix_started?() ->
        []

      apps_paths = Mix.Project.apps_paths() ->
        Enum.filter(Mix.Project.deps_apps(), &is_map_key(apps_paths, &1))

      true ->
        List.wrap(Mix.Project.config()[:app])
    end
  end

  defp mix_started?() do
    Code.loaded?(Mix.Project) and Process.whereis(Mix.ProjectStack) != nil
  end
end
