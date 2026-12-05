defmodule ScenexWeb.HomeLive do
  @moduledoc """
  Public landing page: what Scenex is, the way in (log in, or your
  scenarios), and the tutorial — video, docs and the AI-agent chapter
  (`ScenexWeb.Tutorial`).

  The screenshots in `priv/static/images/landing/` are resized copies of the
  tutorial's (`docs/tutorial/images/`, made by `tutorial/run.sh`).
  """
  use ScenexWeb, :live_view

  alias ScenexWeb.Tutorial

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope}>
      <div class="mx-auto max-w-6xl">
        <%!-- Hero --%>
        <section
          id="home-hero"
          class="grid items-center gap-12 py-8 lg:grid-cols-[minmax(0,5fr)_minmax(0,6fr)] lg:py-16"
        >
          <div class="space-y-6">
            <p class="text-sm font-semibold uppercase tracking-widest text-primary">
              For megagames and live simulation games
            </p>
            <h1 class="text-4xl font-bold leading-tight tracking-tight text-balance sm:text-5xl">
              Write the game. <span class="text-primary">Run the room.</span>
            </h1>
            <p class="max-w-xl text-lg leading-relaxed opacity-80">
              Scenex is where you author a role-based simulation game and stage it live:
              groups decide at their tables, the score on the wall moves, and you set the pace
              from one console.
            </p>
            <div class="flex flex-wrap items-center gap-3 pt-2">
              <.link
                :if={@current_scope}
                id="home-scenarios"
                navigate={~p"/scenarios"}
                class="btn btn-primary btn-lg"
              >
                Go to your scenarios <span aria-hidden="true">→</span>
              </.link>
              <.link
                :if={!@current_scope}
                id="home-log-in"
                navigate={~p"/users/log-in"}
                class="btn btn-primary btn-lg"
              >
                Log in <span aria-hidden="true">→</span>
              </.link>
              <.link :if={@video?} navigate={~p"/tutorial"} class="btn btn-ghost btn-lg">
                <.icon name="hero-play-circle" class="size-6" /> Watch the tutorial
              </.link>
              <a :if={!@video?} href={Tutorial.docs_url()} class="btn btn-ghost btn-lg">
                <.icon name="hero-book-open" class="size-6" /> Read the tutorial
              </a>
            </div>
            <p :if={!@current_scope} class="text-sm opacity-60">
              Accounts are by invitation.
            </p>
          </div>

          <div class="relative pb-10 sm:pr-12">
            <.screen
              src={~p"/images/landing/display-decisions.webp"}
              alt="The projected display: each group's slogan and the four values"
              label="Projected display"
            />
            <div class="absolute -bottom-2 right-0 hidden w-40 overflow-hidden rounded-[1.75rem] border-[6px] border-base-content/90 bg-base-100 shadow-2xl sm:block">
              <img
                src={~p"/images/landing/board-chosen.webp"}
                alt="A group's board on a phone: its values and its decision"
                class="block w-full"
              />
            </div>
          </div>
        </section>

        <%!-- The three screens --%>
        <section id="home-screens" class="py-12 lg:py-16">
          <.section_title
            eyebrow="One show, three screens"
            title="Everyone sees what they need"
          />
          <div class="mt-10 grid gap-6 md:grid-cols-3">
            <.feature icon="hero-tv" title="The projected display">
              The whole room watches the global values, the current beat and, at the end,
              the finale.
            </.feature>
            <.feature icon="hero-device-phone-mobile" title="A board for every group">
              Each group scans a QR code, no login. It sees its own values and makes its
              own decisions.
            </.feature>
            <.feature icon="hero-adjustments-horizontal" title="The game master's console">
              You trigger every beat, in your order, at your pace, and make every final
              call. Nothing fires on its own.
            </.feature>
          </div>
        </section>

        <%!-- From draft to show day --%>
        <section id="home-steps" class="space-y-16 py-12 lg:space-y-24 lg:py-16">
          <.section_title eyebrow="From first draft to show day" title="How it works" />

          <.step
            number="1"
            title="Write it in the browser"
            image={~p"/images/landing/timeline-option.webp"}
            alt="The scenario editor: a beat's option and its effects on a group's values"
          >
            Values, groups, beats with their options and effects, endings and pages for the
            screen, in as many languages as you need. Bring in pictures and videos.
          </.step>

          <.step
            number="2"
            title="Try it before the room does"
            image={~p"/images/landing/dryrun-after.webp"}
            alt="A dry run: decisions made and the board updating"
            flip
          >
            Play the whole game through in a dry run, decide for every group, and watch the
            numbers move. See where it's too easy, too harsh or a dead end.
          </.step>

          <.step
            number="3"
            title="Run the show"
            image={~p"/images/landing/console-live.webp"}
            alt="The game master's console during a live session"
          >
            Start a session, put the display on the projector and the QR codes on the tables.
            Run the same scenario in as many places at once as you like.
          </.step>
        </section>

        <%!-- AI agents --%>
        <section id="home-agents" class="py-12 lg:py-16">
          <div class="flex flex-col gap-6 rounded-box border border-base-300 bg-base-200 p-8 sm:flex-row sm:items-center sm:p-10">
            <div class="grid size-14 shrink-0 place-items-center rounded-2xl bg-primary/10 text-primary">
              <.icon name="hero-sparkles" class="size-7" />
            </div>
            <div class="flex-1 space-y-2">
              <h2 class="text-xl font-semibold">Write with an AI agent</h2>
              <p class="opacity-80">
                Claude, ChatGPT, Cursor and other assistants can draft, balance and translate
                your scenarios. They see only the scenarios you allow, and never more than you
                may do yourself.
              </p>
            </div>
            <a href={Tutorial.docs_url(:agents)} class="btn btn-outline shrink-0">
              How to connect <span aria-hidden="true">→</span>
            </a>
          </div>
        </section>

        <%!-- Tutorial --%>
        <section id="home-tutorial" class="py-12 lg:py-16">
          <.section_title eyebrow="Learn Scenex" title="Start with the tutorial" />
          <div class={[
            "mt-10 grid gap-6",
            if(@video?, do: "md:grid-cols-3", else: "md:grid-cols-2")
          ]}>
            <.learn_card
              :if={@video?}
              navigate={~p"/tutorial"}
              icon="hero-play-circle"
              title="Watch the video"
            >
              A narrated tour: building a megagame and playing it, from the first value to
              the finale.
            </.learn_card>
            <.learn_card href={Tutorial.docs_url()} icon="hero-book-open" title="Read the tutorial">
              Step by step, with screenshots and Common Ground as the running example.
            </.learn_card>
            <.learn_card
              href={Tutorial.docs_url(:agents)}
              icon="hero-sparkles"
              title="Working with an AI agent"
            >
              Connect Claude, ChatGPT or another assistant, and choose what it may see.
            </.learn_card>
          </div>
        </section>

        <footer class="mt-8 flex flex-wrap items-center justify-between gap-4 border-t border-base-300 py-8 text-sm opacity-60">
          <span>Scenex v{Application.spec(:scenex, :vsn)}</span>
          <a href="https://github.com/schub/scenex" class="link link-hover">Source on GitHub</a>
        </footer>
      </div>
    </Layouts.app>
    """
  end

  @impl true
  def mount(_params, _session, socket) do
    {:ok, assign(socket, :video?, Tutorial.available?("scenex-tutorial.mp4"))}
  end

  # ── Pieces ─────────────────────────────────────────────────────────────

  attr :eyebrow, :string, required: true
  attr :title, :string, required: true

  defp section_title(assigns) do
    ~H"""
    <div class="mx-auto max-w-2xl text-center">
      <p class="text-sm font-semibold uppercase tracking-widest text-primary">{@eyebrow}</p>
      <h2 class="mt-2 text-3xl font-bold tracking-tight">{@title}</h2>
    </div>
    """
  end

  # A screenshot in a quiet browser-window frame.
  attr :src, :string, required: true
  attr :alt, :string, required: true
  attr :label, :string, default: nil
  attr :lazy, :boolean, default: false

  defp screen(assigns) do
    ~H"""
    <figure class="overflow-hidden rounded-box border border-base-300 bg-base-200 shadow-xl">
      <div class="flex items-center gap-1.5 border-b border-base-300 px-4 py-2.5">
        <span class="size-2.5 rounded-full bg-base-content/20"></span>
        <span class="size-2.5 rounded-full bg-base-content/20"></span>
        <span class="size-2.5 rounded-full bg-base-content/20"></span>
        <span :if={@label} class="ml-3 text-xs opacity-50">{@label}</span>
      </div>
      <img src={@src} alt={@alt} class="block w-full" loading={if(@lazy, do: "lazy", else: "eager")} />
    </figure>
    """
  end

  attr :icon, :string, required: true
  attr :title, :string, required: true
  slot :inner_block, required: true

  defp feature(assigns) do
    ~H"""
    <div class="rounded-box border border-base-300 p-6 transition hover:-translate-y-0.5 hover:shadow-lg">
      <div class="grid size-11 place-items-center rounded-xl bg-primary/10 text-primary">
        <.icon name={@icon} class="size-6" />
      </div>
      <h3 class="mt-4 font-semibold">{@title}</h3>
      <p class="mt-2 text-sm leading-relaxed opacity-75">{render_slot(@inner_block)}</p>
    </div>
    """
  end

  attr :number, :string, required: true
  attr :title, :string, required: true
  attr :image, :string, required: true
  attr :alt, :string, required: true
  attr :flip, :boolean, default: false
  slot :inner_block, required: true

  defp step(assigns) do
    ~H"""
    <div class={[
      "grid items-center gap-8 lg:gap-14",
      if(@flip,
        do: "lg:grid-cols-[minmax(0,3fr)_minmax(0,2fr)]",
        else: "lg:grid-cols-[minmax(0,2fr)_minmax(0,3fr)]"
      )
    ]}>
      <div class={["space-y-3", @flip && "lg:order-last"]}>
        <span class="grid size-9 place-items-center rounded-full bg-primary text-sm font-bold text-primary-content">
          {@number}
        </span>
        <h3 class="text-2xl font-semibold tracking-tight">{@title}</h3>
        <p class="leading-relaxed opacity-80">{render_slot(@inner_block)}</p>
      </div>
      <.screen src={@image} alt={@alt} lazy />
    </div>
    """
  end

  attr :icon, :string, required: true
  attr :title, :string, required: true
  attr :href, :string, default: nil
  attr :navigate, :string, default: nil
  slot :inner_block, required: true

  defp learn_card(assigns) do
    ~H"""
    <.link
      href={@href}
      navigate={@navigate}
      class="group flex flex-col rounded-box border border-base-300 p-6 transition hover:-translate-y-0.5 hover:border-primary hover:shadow-lg"
    >
      <.icon name={@icon} class="size-8 text-primary" />
      <h3 class="mt-4 font-semibold">{@title}</h3>
      <p class="mt-2 flex-1 text-sm leading-relaxed opacity-75">{render_slot(@inner_block)}</p>
      <span class="mt-4 text-sm font-medium text-primary">
        Open
        <span aria-hidden="true" class="inline-block transition group-hover:translate-x-1">→</span>
      </span>
    </.link>
    """
  end
end
