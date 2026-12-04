defmodule Mix.Tasks.Scenex.DashboardsTest do
  use ExUnit.Case, async: true

  @moduletag :tmp_dir

  setup do
    Mix.shell(Mix.Shell.Process)
    on_exit(fn -> Mix.shell(Mix.Shell.IO) end)
  end

  test "renders every dashboard, Scenex's own included, as valid JSON", %{tmp_dir: dir} do
    Mix.Tasks.Scenex.Dashboards.run([dir])

    for {name, title} <- [{"scenex", "Scenex - Platform"}, {"mcp", "Scenex - MCP"}] do
      dashboard = dir |> Path.join(name <> ".json") |> File.read!() |> Jason.decode!()
      assert dashboard["title"] == title
      assert dashboard["panels"] != []
    end
  end
end
