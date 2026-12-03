defmodule ScenexWeb.MCP.Tools.Authoring do
  @moduledoc """
  Write tools (ADR 0027): create and update a scenario, create/update its
  entities by key (each tool takes a list, applied all or nothing), delete
  one by key. All writing goes through `Scenex.Authoring.ByKey`; every call
  needs `:write` on the scenario, `create_scenario` the connection's
  "may create" switch.
  """
  @behaviour ScenexWeb.MCP.Tools

  alias Scenex.Authoring.ByKey
  alias Scenex.{Connections, Repo}

  @upserts [
    {"upsert_values", "value", "Create or update values (the metrics) by key."},
    {"upsert_groups", "group", "Create or update groups (the teams) by key."},
    {"upsert_labels", "label", "Create or update option labels by key."},
    {"upsert_beats", "beat", "Create or update timeline beats by key."},
    {"upsert_options", "option", "Create or update a beat's options by key."},
    {"upsert_endings", "ending", "Create or update endings by key."},
    {"upsert_pages", "page", "Create or update scoreboard pages by key."}
  ]

  @types Map.new(@upserts, fn {name, type, _} -> {name, type} end)

  @impl true
  def definitions do
    [
      %{
        name: "create_scenario",
        title: "Create a scenario",
        description:
          "Create a new scenario owned by the user; this connection may then write it.",
        inputSchema: %{
          type: "object",
          properties: scenario_fields(),
          required: ["key", "name"]
        },
        annotations: %{openWorldHint: false}
      },
      %{
        name: "update_scenario",
        title: "Update a scenario",
        description: "Change the scenario's own fields and its Overall Index.",
        inputSchema: %{
          type: "object",
          properties: Map.put(scenario_fields(), :scenario, scenario_id()),
          required: ["scenario"]
        },
        annotations: %{idempotentHint: true, openWorldHint: false}
      }
    ] ++
      for {name, type, description} <- @upserts do
        %{
          name: name,
          title: name |> String.replace("_", " ") |> String.capitalize(),
          description: description <> " All or nothing.",
          inputSchema: %{
            type: "object",
            properties: %{
              scenario: scenario_id(),
              items: %{type: "array", items: item_schema(type)}
            },
            required: ["scenario", "items"]
          },
          annotations: %{idempotentHint: true, openWorldHint: false}
        }
      end ++
      [
        %{
          name: "delete_entity",
          title: "Delete by key",
          description: "Delete one value, group, label, beat, option, ending or page.",
          inputSchema: %{
            type: "object",
            properties: %{
              scenario: scenario_id(),
              type: %{type: "string", enum: ByKey.types()},
              key: %{type: "string"},
              beat: %{type: "string", description: "The option's beat (options only)"}
            },
            required: ["scenario", "type", "key"]
          },
          annotations: %{destructiveHint: true, openWorldHint: false}
        }
      ]
  end

  @impl true
  def call("create_scenario", args, scope) do
    base = Map.take(args, ["key", "name", "source_locale"])

    Repo.transaction(fn ->
      with {:ok, scenario} <- Connections.create_scenario(scope, base),
           {:ok, %{warnings: warnings}} <-
             ByKey.update_scenario(scenario, Map.drop(args, ["key", "source_locale"])) do
        %{id: scenario.id, key: scenario.key, warnings: warnings}
      else
        {:error, :unauthorized} ->
          Repo.rollback("This connection may not create scenarios.")

        {:error, %Ecto.Changeset{} = cs} ->
          Repo.rollback(changeset_errors(cs))

        {:error, message} ->
          Repo.rollback(message)
      end
    end)
    |> reply()
  end

  def call("update_scenario", args, scope) do
    with {:ok, scenario} <- writable(args, scope) do
      scenario |> ByKey.update_scenario(Map.delete(args, "scenario")) |> reply()
    end
  end

  def call("delete_entity", args, scope) do
    with {:ok, scenario} <- writable(args, scope) do
      case ByKey.delete(scenario, args["type"], args["key"], args["beat"]) do
        {:ok, what} -> {:ok, %{key: args["key"], action: what}}
        {:error, message} -> {:error, message}
      end
    end
  end

  def call(name, args, scope) when is_map_key(@types, name) do
    with {:ok, scenario} <- writable(args, scope) do
      scenario |> ByKey.upsert(@types[name], args["items"]) |> reply()
    end
  end

  def call(_name, _args, _scope), do: :unknown

  defp writable(args, scope) do
    case Connections.get_scenario(scope, args["scenario"]) do
      {:ok, scenario, :write} ->
        {:ok, scenario}

      {:ok, _scenario, :read} ->
        {:error, "This connection may only read this scenario."}

      {:error, :not_found} ->
        {:error, "No scenario with that id, or this connection has no access to it."}
    end
  end

  defp reply({:ok, data}), do: {:ok, data}
  defp reply({:error, message}) when is_binary(message), do: {:error, message}

  defp changeset_errors(cs) do
    cs
    |> Ecto.Changeset.traverse_errors(fn {message, _opts} -> message end)
    |> Enum.map_join("; ", fn {field, messages} -> "#{field} #{Enum.join(messages, ", ")}" end)
  end

  # ── Schemas: types only; meaning lives in the authoring guide ─────────

  defp scenario_id, do: %{type: "string", description: "Scenario id"}
  defp loc, do: %{type: "object", additionalProperties: %{type: "string"}}
  defp str, do: %{type: "string"}
  defp num, do: %{type: "number"}
  defp int, do: %{type: "integer"}
  defp nullable(type), do: %{type: [type, "null"]}

  defp scenario_fields do
    %{
      key: str(),
      name: loc(),
      tagline: loc(),
      description: loc(),
      director_notes: loc(),
      source_locale: str(),
      change_highlight_seconds: int(),
      overall_index: %{
        type: "object",
        properties: %{
          name: loc(),
          description: loc(),
          formula: nullable("string"),
          min: nullable("number"),
          max: nullable("number"),
          viz_min: nullable("number"),
          viz_max: nullable("number"),
          bands: %{type: "array", items: loc(), description: "Band names, worst to best"}
        }
      }
    }
  end

  defp item_schema(type) do
    {props, required} = item_fields(type)

    %{
      type: "object",
      properties: Map.merge(%{key: str(), new_key: str(), position: int()}, props),
      required: ["key" | required]
    }
  end

  defp item_fields("value") do
    {%{
       name: loc(),
       description: loc(),
       director_notes: loc(),
       input_scope: %{type: "string", enum: ["per_group", "per_participant"]},
       aggregation: str(),
       min: nullable("number"),
       max: nullable("number"),
       default_value: nullable("number"),
       steps: %{
         type: "array",
         items: %{type: "object", properties: %{emoji: str(), name: loc()}, required: ["emoji"]}
       }
     }, []}
  end

  defp item_fields("group") do
    {%{
       name: loc(),
       description: loc(),
       director_notes: loc(),
       initial_values: %{type: "object", additionalProperties: num()}
     }, []}
  end

  defp item_fields("label") do
    {%{
       name: loc(),
       director_notes: loc(),
       color: %{
         type: "string",
         enum: ~w(neutral primary secondary accent info success warning error)
       },
       icon: str()
     }, []}
  end

  defp item_fields("beat") do
    {%{
       title: loc(),
       description: loc(),
       director_notes: loc(),
       kind: %{type: "string", enum: ["event", "election", "sidequest"]},
       deadline_seconds: nullable("integer")
     }, []}
  end

  defp item_fields("option") do
    {%{
       beat: str(),
       group: str(),
       name: loc(),
       director_notes: loc(),
       condition: nullable("string"),
       outcome: %{type: "string", enum: ["success", "failure"]},
       is_default: %{type: "boolean"},
       labels: %{type: "array", items: str()},
       effects: %{
         type: "array",
         items: %{
           type: "object",
           properties: %{value: str(), group: str(), delta: num()},
           required: ["value", "delta"]
         }
       }
     }, ["beat"]}
  end

  defp item_fields("ending") do
    {%{
       title: loc(),
       description: loc(),
       director_notes: loc(),
       condition: nullable("string"),
       priority: int()
     }, []}
  end

  defp item_fields("page"), do: {%{content: loc()}, []}
end
