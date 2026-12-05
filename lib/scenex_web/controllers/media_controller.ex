defmodule ScenexWeb.MediaController do
  @moduledoc """
  Serves media files under the stable public path `/media/<id>/<filename>`.

  No auth — the unguessable id is the access token, like the play QR codes.
  Handles range requests (`ScenexWeb.SendRanged`).
  """
  use ScenexWeb, :controller

  import ScenexWeb.SendRanged

  alias Scenex.Media

  def show(conn, %{"id" => id, "filename" => filename}) do
    with %{filename: ^filename} = file <- Media.get_file(id),
         path = Scenex.Media.Storage.Local.path(Media.key(file)),
         {:ok, %File.Stat{size: size, type: :regular}} <- File.stat(path) do
      conn
      |> put_resp_content_type(file.content_type)
      # The id makes the URL unique forever — cache hard.
      |> put_resp_header("cache-control", "public, max-age=31536000, immutable")
      |> send_ranged(path, size)
    else
      _ -> send_resp(conn, 404, "not found")
    end
  end
end
