defmodule ScenexWeb.Tutorial do
  @moduledoc """
  Where the tutorial lives for visitors: the docs on GitHub, and the
  narrated video (`tutorial/run.sh --video`), which is not in git. The video
  and its captions are copied by hand into `<MEDIA_DIR>/tutorial/` on the
  server (see `docs/deployment.md`) and served by
  `ScenexWeb.TutorialController`; until they are there, `/tutorial` shows only
  the docs link.

  Media files live under `<MEDIA_DIR>/<uuid>/`, so the `tutorial/` folder
  can't collide with them. Tests point `:dir` elsewhere
  (`config :scenex, ScenexWeb.Tutorial, dir: …`).
  """

  @docs_url "https://github.com/schub/scenex/blob/main/docs/tutorial/index.md"

  # The only files served, with their content types.
  @files %{
    "scenex-tutorial.mp4" => "video/mp4",
    "scenex-tutorial.vtt" => "text/vtt"
  }

  @doc "The tutorial documentation (the released version, on GitHub)."
  def docs_url, do: @docs_url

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
