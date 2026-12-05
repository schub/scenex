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
        <div class="space-y-3">
          <p class="text-sm font-semibold uppercase tracking-widest text-primary">Learn Scenex</p>
          <h1 class="text-3xl font-bold tracking-tight sm:text-4xl">The tutorial</h1>
          <p class="max-w-2xl text-lg opacity-80">
            How to write a scenario in Scenex and run it as a live show.
          </p>
        </div>

        <video
          :if={@video?}
          id="tutorial-video"
          class="aspect-video w-full rounded-box bg-black shadow-xl"
          poster={~p"/images/landing/display-decisions.webp"}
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

        <div class="grid gap-4 sm:grid-cols-2">
          <a
            id="tutorial-docs"
            href={Tutorial.docs_url()}
            class="group rounded-box border border-base-300 p-6 transition hover:border-primary hover:shadow-lg"
          >
            <.icon name="hero-book-open" class="size-7 text-primary" />
            <h2 class="mt-3 font-semibold">Read the tutorial</h2>
            <p class="mt-1 text-sm opacity-75">
              Step by step, with screenshots: writing a scenario, testing it and running the show.
            </p>
          </a>
          <a
            id="tutorial-agents"
            href={Tutorial.docs_url(:agents)}
            class="group rounded-box border border-base-300 p-6 transition hover:border-primary hover:shadow-lg"
          >
            <.icon name="hero-sparkles" class="size-7 text-primary" />
            <h2 class="mt-3 font-semibold">Working with an AI agent</h2>
            <p class="mt-1 text-sm opacity-75">
              Connect Claude, ChatGPT or another assistant, and choose what it may see.
            </p>
          </a>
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
