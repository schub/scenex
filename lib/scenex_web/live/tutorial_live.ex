defmodule ScenexWeb.TutorialLive do
  @moduledoc """
  Public tutorial page: the narrated video, once it has been uploaded
  (`ScenexWeb.Tutorial`), and the link to the tutorial documentation.
  """
  use ScenexWeb, :live_view

  alias ScenexWeb.Tutorial

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope}>
      <div class="mx-auto max-w-4xl space-y-8 py-10">
        <.header>
          Tutorial
          <:subtitle>
            How to write a scenario in Scenex and run it as a live show.
          </:subtitle>
        </.header>

        <video
          :if={@video?}
          id="tutorial-video"
          class="aspect-video w-full rounded-box bg-black shadow"
          controls
          preload="metadata"
          playsinline
        >
          <source src={~p"/tutorial/scenex-tutorial.mp4"} type="video/mp4" />
          <track
            :if={@captions?}
            kind="captions"
            src={~p"/tutorial/scenex-tutorial.vtt"}
            srclang="en"
            label="English"
          />
        </video>

        <div class="flex flex-wrap items-center gap-3">
          <a id="tutorial-docs" href={Tutorial.docs_url()} class="btn btn-primary">
            Read the tutorial <span aria-hidden="true">→</span>
          </a>
          <span class="text-sm opacity-70">
            Step by step, with screenshots: writing a scenario, testing it, running the show,
            and working with an AI agent.
          </span>
        </div>
      </div>
    </Layouts.app>
    """
  end

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(:page_title, "Tutorial")
     |> assign(:video?, Tutorial.available?("scenex-tutorial.mp4"))
     |> assign(:captions?, Tutorial.available?("scenex-tutorial.vtt"))}
  end
end
