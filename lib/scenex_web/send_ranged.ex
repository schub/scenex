defmodule ScenexWeb.SendRanged do
  @moduledoc """
  Send a file honouring a single-part HTTP `Range` request, which iOS Safari
  requires before it plays video or audio at all. Used for media
  (`ScenexWeb.MediaController`) and the tutorial video
  (`ScenexWeb.TutorialController`).
  """

  import Plug.Conn

  @doc "Send `path` (of `size` bytes): 206 for a satisfiable range, else 200."
  def send_ranged(conn, path, size) do
    conn = put_resp_header(conn, "accept-ranges", "bytes")

    case requested_range(conn, size) do
      nil ->
        send_file(conn, 200, path)

      {first, last} ->
        conn
        |> put_resp_header("content-range", "bytes #{first}-#{last}/#{size}")
        |> send_file(206, path, first, last - first + 1)
    end
  end

  # A single "bytes=first-last" range (either bound may be open); anything
  # unparsable or unsatisfiable falls back to the full file.
  defp requested_range(conn, size) do
    with [header] <- get_req_header(conn, "range"),
         %{"first" => first, "last" => last} <-
           Regex.named_captures(~r/^bytes=(?<first>\d*)-(?<last>\d*)$/, header),
         {first, last} <- resolve_range(first, last, size),
         true <- first <= last and first < size do
      {first, min(last, size - 1)}
    else
      _ -> nil
    end
  end

  defp resolve_range("", "", _size), do: nil
  defp resolve_range("", suffix, size), do: {max(size - String.to_integer(suffix), 0), size - 1}
  defp resolve_range(first, "", size), do: {String.to_integer(first), size - 1}
  defp resolve_range(first, last, _size), do: {String.to_integer(first), String.to_integer(last)}
end
