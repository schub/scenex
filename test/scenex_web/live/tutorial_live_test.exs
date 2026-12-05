defmodule ScenexWeb.TutorialLiveTest do
  # Points ScenexWeb.Tutorial at a tmp dir through the app env.
  use ScenexWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  @moduletag :tmp_dir

  setup %{tmp_dir: dir} do
    previous = Application.get_env(:scenex, ScenexWeb.Tutorial)
    Application.put_env(:scenex, ScenexWeb.Tutorial, dir: dir)
    on_exit(fn -> Application.put_env(:scenex, ScenexWeb.Tutorial, previous) end)
  end

  describe "before the video is uploaded" do
    test "the page and the landing page link only the docs", %{conn: conn} do
      {:ok, lv, _html} = live(conn, ~p"/tutorial")
      refute has_element?(lv, "#tutorial-video")
      assert has_element?(lv, ~s(#tutorial-docs[href="#{ScenexWeb.Tutorial.docs_url()}"]))

      assert has_element?(
               lv,
               ~s(#tutorial-agents[href="#{ScenexWeb.Tutorial.docs_url(:agents)}"])
             )

      {:ok, home, _html} = live(conn, ~p"/")
      assert has_element?(home, ~s(#home-tutorial a[href="#{ScenexWeb.Tutorial.docs_url()}"]))

      assert has_element?(
               home,
               ~s(#home-agents a[href="#{ScenexWeb.Tutorial.docs_url(:agents)}"])
             )

      refute has_element?(home, ~s(a[href="/tutorial"]))

      assert conn |> get("/tutorial/scenex-tutorial.mp4") |> response(404)
    end
  end

  describe "with the video uploaded" do
    setup %{tmp_dir: dir} do
      File.write!(Path.join(dir, "scenex-tutorial.mp4"), "0123456789")
      File.write!(Path.join(dir, "scenex-tutorial.vtt"), "WEBVTT\n")
      File.write!(Path.join(dir, "secret.txt"), "no")
      :ok
    end

    test "the page plays it with captions; the landing page links it", %{conn: conn} do
      {:ok, lv, _html} = live(conn, ~p"/tutorial")
      assert has_element?(lv, ~s(#tutorial-video source[src="/tutorial/scenex-tutorial.mp4"]))
      assert has_element?(lv, ~s(#tutorial-video track[src="/tutorial/scenex-tutorial.vtt"]))

      {:ok, home, _html} = live(conn, ~p"/")
      assert has_element?(home, ~s(#home-tutorial a[href="/tutorial"]))
    end

    test "serves the files with ranges, and nothing else", %{conn: conn} do
      full = get(conn, "/tutorial/scenex-tutorial.mp4")
      assert response(full, 200) == "0123456789"
      assert response_content_type(full, :mp4) =~ "video/mp4"
      assert get_resp_header(full, "accept-ranges") == ["bytes"]

      part = conn |> put_req_header("range", "bytes=2-4") |> get("/tutorial/scenex-tutorial.mp4")
      assert response(part, 206) == "234"
      assert get_resp_header(part, "content-range") == ["bytes 2-4/10"]

      vtt = get(conn, "/tutorial/scenex-tutorial.vtt")
      assert response(vtt, 200) == "WEBVTT\n"
      assert [type] = get_resp_header(vtt, "content-type")
      assert type =~ "text/vtt"

      assert conn |> get("/tutorial/secret.txt") |> response(404)
      assert conn |> get("/tutorial/..%2Fsecret.txt") |> response(404)
    end
  end
end
