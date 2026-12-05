defmodule ScenexWeb.Tutorial do
  @moduledoc """
  Where the tutorial lives for visitors: the docs on GitHub, and the
  narrated video (`tutorial/run.sh --video`), which is not in git. The video
  and its captions are uploaded by `deploy.sh` into `<MEDIA_DIR>/tutorial/` on the
  server (see `docs/deployment.md`) and served by
  `ScenexWeb.TutorialController`; until they are there, `/tutorial` shows only
  the docs link.

  Media files live under `<MEDIA_DIR>/<uuid>/`, so the `tutorial/` folder
  can't collide with them. Tests point `:dir` elsewhere
  (`config :scenex, ScenexWeb.Tutorial, dir: …`).
  """

  @docs "https://github.com/schub/scenex/blob/main/docs/tutorial/"

  # The only files served, with their content types.
  @files %{
    "scenex-tutorial.mp4" => "video/mp4",
    "scenex-tutorial.vtt" => "text/vtt"
  }

  @doc """
  A page of the tutorial documentation (the released version, on GitHub):
  the contents by default, `:agents` for working with an AI agent.
  """
  def docs_url(page \\ :index)
  def docs_url(:index), do: @docs <> "index.md"
  def docs_url(:agents), do: @docs <> "14-working-with-an-ai-agent.md"

  @doc "The content type of a servable tutorial file, or `nil`."
  def content_type(filename), do: Map.get(@files, filename)

  @doc "The file's path on disk (whether or not it exists)."
  def path(filename), do: Path.join(dir(), filename)

  @doc "Whether the file has been uploaded."
  def available?(filename), do: content_type(filename) != nil and File.regular?(path(filename))

  defp dir do
    Application.get_env(:scenex, __MODULE__, [])[:dir] ||
      Path.join(Application.fetch_env!(:scenex, Scenex.Media)[:dir], "tutorial")
  end
end
