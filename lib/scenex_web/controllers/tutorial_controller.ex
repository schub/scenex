defmodule ScenexWeb.TutorialController do
  @moduledoc """
  Serves the tutorial video and its captions at `/tutorial/<file>` — only the
  files `ScenexWeb.Tutorial` names, with range requests
  (`ScenexWeb.SendRanged`). Public, like the landing page.
  """
  use ScenexWeb, :controller

  import ScenexWeb.SendRanged

  alias ScenexWeb.Tutorial

  def show(conn, %{"file" => file}) do
    with type when is_binary(type) <- Tutorial.content_type(file),
         path = Tutorial.path(file),
         {:ok, %File.Stat{size: size, type: :regular}} <- File.stat(path) do
      conn
      |> put_resp_content_type(type)
      # Same URL for every new recording: let caches check back hourly.
      |> put_resp_header("cache-control", "public, max-age=3600")
      |> send_ranged(path, size)
    else
      _ -> send_resp(conn, 404, "not found")
    end
  end
end
