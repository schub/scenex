defmodule ScenexWeb.MCP.Tools.Read do
  @moduledoc "Read-only tools: list and read scenarios, list media, the authoring guide."
  @behaviour ScenexWeb.MCP.Tools

  alias Scenex.{Connections, I18n, Media}
  alias Scenex.Authoring.Document
  alias ScenexWeb.MCP.Tools

  @external_resource guide_path = Path.join(:code.priv_dir(:scenex), "mcp/authoring_guide.md")
  @guide File.read!(guide_path)

  @impl true
  def definitions do
    [
      %{
        name: "list_scenarios",
        title: "List scenarios",
        description: "The scenarios this connection may see, with read or write access.",
        inputSchema: %{type: "object", properties: %{}},
        annotations: Tools.read_only()
      },
      %{
        name: "get_scenario",
        title: "Read a scenario",
        description:
          "A whole scenario as one document: values, groups, labels, timeline, endings, pages.",
        inputSchema:
          put_in(Tools.scenario_input(), [:properties, :locales], %{
            type: "array",
            items: %{type: "string"},
            description: "Only these languages in text fields (default: all)"
          }),
        annotations: Tools.read_only()
      },
      %{
        name: "list_media",
        title: "List media",
        description: "A scenario's images, videos and audio, with the URLs to use in Markdown.",
        inputSchema: Tools.scenario_input(),
        annotations: Tools.read_only()
      },
      %{
        name: "get_authoring_guide",
        title: "Authoring guide",
        description:
          "How scenarios work: entities, keys, localized fields, formula and condition syntax.",
        inputSchema: %{type: "object", properties: %{}},
        annotations: Tools.read_only()
      }
    ]
  end

  @impl true
  def call("list_scenarios", _args, scope) do
    scenarios =
      for {scenario, access} <- Connections.list_scenarios(scope) do
        %{
          id: scenario.id,
          key: scenario.key,
          name: I18n.t(scenario.name, scenario.source_locale),
          source_locale: scenario.source_locale,
          visibility: scenario.visibility,
          access: access
        }
      end

    {:ok, %{scenarios: scenarios}}
  end

  def call("get_scenario", args, scope) do
    with {:ok, scenario, access} <- fetch(args, scope) do
      locales = if is_list(args["locales"]), do: Enum.filter(args["locales"], &is_binary/1)
      {:ok, scenario |> Document.build(locales: locales) |> Map.put(:access, access)}
    end
  end

  def call("list_media", args, scope) do
    with {:ok, scenario, _access} <- fetch(args, scope) do
      media =
        for file <- Media.list_files(scenario) do
          %{
            url: Media.public_path(file),
            filename: file.filename,
            kind: Media.kind(file),
            content_type: file.content_type,
            size: file.size
          }
        end

      {:ok, %{media: media}}
    end
  end

  def call("get_authoring_guide", _args, _scope) do
    {:text, @guide <> "\nSupported locales: " <> Enum.join(I18n.locales(), ", ") <> "\n"}
  end

  def call(_name, _args, _scope), do: :unknown

  defp fetch(args, scope) do
    case Connections.get_scenario(scope, args["scenario"]) do
      {:ok, scenario, access} ->
        {:ok, scenario, access}

      {:error, :not_found} ->
        {:error, "No scenario with that id, or this connection has no access to it."}
    end
  end
end
