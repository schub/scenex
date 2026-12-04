defmodule ScenexWeb.MCP.Prompts do
  @moduledoc """
  MCP prompts (ADR 0027): ready-made starting points the user picks from the
  client's menu (Claude Desktop's "+" menu, a slash command in Claude Code) —
  for authors who don't know what to ask for. Each one tells the agent how
  to go about the job and to show its plan before writing.
  """

  @prompts [
    %{
      name: "draft_scenario",
      title: "Draft a new scenario",
      description: "Outline a new scenario about a topic, then build it once you agree.",
      arguments: [
        %{name: "topic", description: "What the evening is about", required: true},
        %{name: "languages", description: "e.g. English and German", required: false}
      ]
    },
    %{
      name: "balance_scenario",
      title: "Balance a scenario",
      description: "Look for unbalanced options, values and endings, and suggest fixes.",
      arguments: [%{name: "scenario", description: "Name or key of the scenario", required: true}]
    },
    %{
      name: "translate_scenario",
      title: "Translate a scenario",
      description: "Add a language to every audience text of a scenario.",
      arguments: [
        %{name: "scenario", description: "Name or key of the scenario", required: true},
        %{name: "language", description: "e.g. Polish", required: true}
      ]
    }
  ]

  def list, do: @prompts

  @doc "The prompt's messages, or `{:error, message}`."
  def get(name, args) do
    with %{} = prompt <-
           Enum.find(@prompts, &(&1.name == name)) || {:error, "Unknown prompt: #{name}"},
         :ok <- required(prompt, args) do
      {:ok,
       %{
         description: prompt.description,
         messages: [%{role: "user", content: %{type: "text", text: text(name, args)}}]
       }}
    end
  end

  defp required(prompt, args) do
    missing = for %{name: n, required: true} <- prompt.arguments, blank?(args[n]), do: n

    if missing == [],
      do: :ok,
      else: {:error, "Missing argument(s): #{Enum.join(missing, ", ")}"}
  end

  defp blank?(value), do: not is_binary(value) or String.trim(value) == ""

  defp text("draft_scenario", args) do
    languages = if blank?(args["languages"]), do: "English", else: args["languages"]

    """
    Draft a new Scenex scenario about: #{args["topic"]}

    1. Read get_authoring_guide first.
    2. Propose an outline — the values, the groups, the beats with their kind \
    (event, vote, wildcard), the endings — and wait for my go-ahead before \
    creating anything.
    3. Then build it with create_scenario and the upsert tools, in #{languages}.

    Keep it playable in one evening: a handful of values, 4–6 groups, 8–12 beats. \
    Every option should be a real dilemma, not one obvious best choice.
    """
  end

  defp text("balance_scenario", args) do
    """
    Check the balance of the scenario "#{args["scenario"]}" (find it with list_scenarios).

    Read get_authoring_guide, then the scenario with get_scenario (one language is enough). \
    Look for options that are better than the alternatives in every way, values that run \
    into their limits, beats that barely move the board, and endings that can never — or \
    always — be reached. Use simulate to play the show through as a careful, a reckless \
    and a mixed room (several runs for mixed and random), with a few assumed hand counts.

    Report what you found and suggest concrete changes. Change nothing until I agree.
    """
  end

  defp text("translate_scenario", args) do
    """
    Translate the scenario "#{args["scenario"]}" (find it with list_scenarios) into #{args["language"]}.

    Read get_authoring_guide, then get_scenario. Translate every audience text — names, \
    titles, descriptions, page content, label names, value steps, the Overall Index name, \
    description and bands — and the director notes. Keep keys, formulas, conditions, \
    Markdown formatting and media URLs exactly as they are. Write only the new language, \
    with the upsert tools and update_scenario; the other languages stay untouched.

    Finally, tell me what you translated and anything you were unsure about.
    """
  end
end
