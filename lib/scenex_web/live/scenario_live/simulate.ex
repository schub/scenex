defmodule ScenexWeb.ScenarioLive.Simulate do
  @moduledoc """
  Ephemeral dry-run / what-if sandbox for a scenario definition (Phase 2).

  Builds a pure `Scenex.Engine.Sim` from the scenario's values, groups and
  initial values, then walks the timeline: pick each group's option on events,
  declare election winners (outcome matrices apply), adjudicate sidequests
  (success/failure bundles apply), watch gates lock and unlock, and see which
  endings the final board recommends. Nothing is persisted — this is a
  keyboard sanity-check of the same engine the live sessions use.

  Gates are evaluated against the state *before* their element (elements by
  `position`), mirroring live-play semantics: earlier decisions open or close
  later paths, and an element's own selections never gate itself.

  Layout (like the GM console): the page fills the window and never scrolls.
  A compact timeline list (left) jumps to a beat and follows the scroll; every
  beat sits in one scrolling middle column; the right panel — board, Overall
  Index, what-if hand counts, endings — is always in view (pinned on top below
  `xl`). The last click's changes show as deltas on the board, and hovering an
  option previews exactly what clicking it would change (`data-preview`,
  computed here by re-folding the selections with that click applied).

  Per-participant values have no audience in a dry run, so the author sets an
  assumed hand-count average per value ("what-if") — recorded into the sim as
  a one-entry tally, so the Overall Index, gates and endings see it.
  """
  use ScenexWeb, :live_view

  alias Scenex.Authoring
  alias Scenex.Engine.{Condition, Index, Scale, Sim}
  alias Scenex.I18n

  @locale_choices Scenex.I18n.locales()

  # Shown on a board cell while an option that would change it is hovered;
  # the hook only sets `data-preview-delta`.
  @preview_classes [
    "data-[preview-delta]:bg-info/15",
    "data-[preview-delta]:after:ml-1",
    "data-[preview-delta]:after:text-[0.75em]",
    "data-[preview-delta]:after:font-semibold",
    "data-[preview-delta]:after:text-info",
    "data-[preview-delta]:after:content-[attr(data-preview-delta)]"
  ]

  defp preview_classes, do: Enum.join(@preview_classes, " ")

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} fill>
      <div id="dry-run" class="flex h-full flex-col gap-3">
        <header class="flex shrink-0 flex-wrap items-center gap-x-3 gap-y-2 rounded-box bg-base-200 px-4 py-2">
          <h1 class="truncate text-lg font-semibold">
            {I18n.t!(@scenario.name, @locale, default: "Untitled scenario")}
          </h1>
          <span class="badge badge-sm badge-accent badge-soft">Dry run</span>
          <div id="dry-run-progress" class="flex items-center gap-2 text-sm">
            <progress
              class="progress progress-primary w-24"
              value={@decided}
              max={max(@total_slots, 1)}
            />
            <span class="tabular-nums opacity-70">{@decided}/{@total_slots} decisions made</span>
          </div>

          <div class="ml-auto flex flex-wrap items-center gap-2">
            <form id="locale-form" phx-change="set_locale">
              <select
                name="locale"
                class="select select-sm w-auto"
                title="Language the content is shown in"
              >
                <option :for={loc <- @locales} value={loc} selected={loc == @locale}>
                  {I18n.locale_name(loc)}
                </option>
              </select>
            </form>
            <button
              id="reset"
              type="button"
              phx-click="reset"
              disabled={@decided == 0 and @whatif == %{}}
              data-confirm="Clear every pick and what-if, and start over?"
              class="btn btn-sm btn-ghost"
            >
              ↺ Reset
            </button>
            <.link navigate={~p"/scenarios/#{@scenario.id}"} class="btn btn-sm btn-ghost">
              ← Editor
            </.link>
          </div>
        </header>

        <p :if={@value_defs == [] or @groups == []} class="py-10 text-center opacity-70">
          This scenario needs at least one value and one group to simulate.
        </p>

        <div
          :if={@value_defs != [] and @groups != []}
          class="grid min-h-0 flex-1 grid-cols-1 grid-rows-[auto_minmax(0,1fr)] gap-3 lg:grid-cols-[15rem_minmax(0,1fr)] xl:grid-cols-[15rem_minmax(0,1fr)_26rem] xl:grid-rows-[minmax(0,1fr)]"
        >
          <%!-- Timeline: jump to a beat, see how far each one is decided --%>
          <nav
            id="timeline"
            class="hidden min-h-0 overflow-y-auto rounded-box border border-base-300 bg-base-100 lg:block"
          >
            <div class="sticky top-0 z-10 flex items-center justify-between border-b border-base-200 bg-base-100/95 px-3 py-2 backdrop-blur">
              <span class="text-xs font-semibold uppercase tracking-wider opacity-60">
                Timeline
              </span>
              <span class="text-xs tabular-nums opacity-50">{length(@timeline_elements)} beats</span>
            </div>
            <ol class="space-y-0.5 p-1.5">
              <li :for={%{timeline_element: e} <- @timeline_elements}>
                <a
                  href={"#beat-#{e.id}"}
                  id={"beat-row-#{e.id}"}
                  class={[
                    "flex items-center gap-2 rounded-lg px-2 py-1.5 transition-colors",
                    (@active_beat == e.id && "bg-primary/10 ring-1 ring-primary/30") ||
                      "hover:bg-base-200"
                  ]}
                >
                  <.progress_mark progress={@progress[e.id]} />
                  <span class="min-w-0 flex-1">
                    <span class="block truncate text-sm font-medium">
                      <span class="tabular-nums opacity-40">{e.position}.</span>
                      {I18n.t!(e.title, @locale, default: e.key)}
                    </span>
                    <span class="block text-[11px] leading-tight opacity-60">
                      {kind_label(e.kind)} · {progress_text(@progress[e.id])}
                    </span>
                  </span>
                </a>
              </li>
            </ol>
          </nav>

          <%!-- Every beat in one scrolling column --%>
          <div
            id="beats"
            phx-hook=".DryRun"
            class="min-h-0 overflow-y-auto scroll-smooth rounded-box border border-base-300 bg-base-100"
          >
            <p :if={@timeline_elements == []} class="py-10 text-center text-sm opacity-60">
              This scenario has no timeline yet.
            </p>
            <section
              :for={%{timeline_element: e, options: opts} <- @timeline_elements}
              id={"beat-#{e.id}"}
              data-beat={e.id}
              class="border-b border-base-200 last:border-b-0"
            >
              <h3 class="sticky top-0 z-10 flex items-center gap-2 border-b border-base-200 bg-base-100/95 px-5 py-2.5 backdrop-blur">
                <span class="tabular-nums opacity-40">{e.position}.</span>
                <span class="truncate font-semibold">
                  {I18n.t!(e.title, @locale, default: e.key)}
                </span>
                <span class="badge badge-sm badge-ghost shrink-0">{kind_label(e.kind)}</span>
                <span class="ml-auto shrink-0 text-xs tabular-nums opacity-60">
                  {progress_text(@progress[e.id])}
                </span>
              </h3>

              <div class="space-y-1 px-5 py-3">
                <%!-- Event: each group picks --%>
                <div
                  :for={g <- @groups}
                  :if={e.kind == :event}
                  class="grid items-start gap-x-4 gap-y-1 border-b border-base-200/60 py-2 last:border-b-0 sm:grid-cols-[10rem_minmax(0,1fr)]"
                >
                  <h4 class="pt-1.5 text-sm font-medium opacity-70">
                    {I18n.t!(g.name, @locale, default: g.key)}
                  </h4>
                  <div class="flex flex-wrap gap-2">
                    <.sim_option
                      :for={o <- options_for_group(opts, g.id)}
                      option={o}
                      selected={@selections[{e.id, g.id}] == o.id}
                      locked={MapSet.member?(@locked, o.id)}
                      preview={@previews[o.id]}
                      slot_value={g.id}
                      element_id={e.id}
                      locale={@locale}
                      value_index={@value_index}
                      groups_index={@groups_index}
                    />
                    <span :if={options_for_group(opts, g.id) == []} class="pt-1.5 text-xs opacity-50">
                      No options for this group.
                    </span>
                  </div>
                </div>

                <%!-- Election: declare the winner --%>
                <div :if={e.kind == :election} class="space-y-2">
                  <h4 class="text-sm font-medium opacity-70">
                    All players vote — declare the winning option:
                  </h4>
                  <div class="flex flex-wrap gap-2">
                    <.sim_option
                      :for={o <- opts}
                      option={o}
                      selected={@selections[{e.id, :winner}] == o.id}
                      locked={MapSet.member?(@locked, o.id)}
                      preview={@previews[o.id]}
                      slot_value="winner"
                      element_id={e.id}
                      locale={@locale}
                      value_index={@value_index}
                      groups_index={@groups_index}
                    />
                    <span :if={opts == []} class="text-xs opacity-50">No ballot options.</span>
                  </div>
                </div>

                <%!-- Sidequest: adjudicate --%>
                <div :if={e.kind == :sidequest} class="space-y-2">
                  <h4 class="text-sm font-medium opacity-70">GM adjudicates the outcome:</h4>
                  <div class="flex flex-wrap gap-2">
                    <.sim_option
                      :for={o <- Enum.sort_by(opts, &(&1.outcome != :success))}
                      option={o}
                      selected={@selections[{e.id, :outcome}] == o.id}
                      locked={false}
                      preview={@previews[o.id]}
                      slot_value="outcome"
                      element_id={e.id}
                      locale={@locale}
                      value_index={@value_index}
                      groups_index={@groups_index}
                    />
                    <span :if={opts == []} class="text-xs opacity-50">No outcomes defined.</span>
                  </div>
                </div>
              </div>
            </section>
          </div>

          <%!-- Always in view: the board and where it leads. Pinned on top
          below xl, its own column from xl up. --%>
          <aside
            id="board-panel"
            class="order-first col-span-full max-h-[42vh] min-h-0 space-y-5 overflow-y-auto rounded-box border border-base-300 bg-base-100 p-4 lg:grid lg:grid-cols-[minmax(0,3fr)_minmax(0,2fr)] lg:items-start lg:gap-x-6 lg:space-y-0 xl:order-none xl:col-span-1 xl:block xl:max-h-none xl:space-y-5"
          >
            <section id="board" class="space-y-2">
              <h3 class="text-xs font-semibold uppercase tracking-wider opacity-60">Board</h3>
              <table
                :if={@group_dims != []}
                class="table table-xs w-full table-fixed [&_td]:px-1 [&_th]:px-1"
              >
                <thead>
                  <tr>
                    <th class="w-[34%]"></th>
                    <th
                      :for={vd <- @group_dims}
                      class="truncate text-right"
                      title={"#{I18n.t!(vd.name, @locale, default: vd.key)} — global: #{vd.aggregation}"}
                    >
                      {I18n.t!(vd.name, @locale, default: vd.key)}
                    </th>
                  </tr>
                </thead>
                <tbody>
                  <tr :for={g <- @groups}>
                    <td class="truncate font-medium" title={I18n.t!(g.name, @locale, default: g.key)}>
                      {I18n.t!(g.name, @locale, default: g.key)}
                    </td>
                    <td
                      :for={vd <- @group_dims}
                      id={cell_id({:cell, vd.id, g.id})}
                      class={[
                        "whitespace-nowrap text-right tabular-nums",
                        cell_class(@sim, vd, g.id),
                        preview_classes()
                      ]}
                    >
                      <.board_value
                        value={Sim.get(@sim, vd.id, g.id)}
                        change={@deltas[{:cell, vd.id, g.id}]}
                        id={"#{cell_id({:cell, vd.id, g.id})}-v#{@rev}"}
                      />
                    </td>
                  </tr>
                  <tr class="border-t-2 border-base-300 font-semibold">
                    <td>Global</td>
                    <td
                      :for={vd <- @group_dims}
                      id={cell_id({:global, vd.id})}
                      class={["whitespace-nowrap text-right tabular-nums", preview_classes()]}
                    >
                      <.board_value
                        value={@globals[vd.id]}
                        change={@deltas[{:global, vd.id}]}
                        id={"#{cell_id({:global, vd.id})}-v#{@rev}"}
                      />
                    </td>
                  </tr>
                </tbody>
              </table>

              <%!-- Overall Index — exact number and precise current band, unlike
              the audience scoreboard (which only ever shows the worst/best
              labels fixed at the ends, never a number or the current specific
              band). This is a debugging readout for the author. --%>
              <div
                :if={@overall_index_score}
                id={cell_id(:index)}
                class={["rounded bg-base-200 px-3 py-2 text-sm", preview_classes()]}
              >
                <span class="font-semibold">{overall_index_label(@scenario, @locale)}:</span>
                <.board_value
                  value={@overall_index_score}
                  change={@deltas[:index]}
                  id={"index-v#{@rev}"}
                />
                <span :if={@overall_index_bands != []} class="ml-1 opacity-70">
                  ({overall_index_band_label(
                    @overall_index_score,
                    @scenario,
                    @overall_index_bands,
                    @locale
                  )})
                </span>
                <span :if={@overall_index_bands == []} class="ml-1 opacity-50">
                  (no bands defined yet — scoreboard section won't show)
                </span>
              </div>
            </section>

            <%!-- Beside the board below xl, under it from xl up --%>
            <div class="space-y-5">
              <%!-- No audience in a dry run: assume a hand-count average --%>
              <section :if={@participant_dims != []} id="whatif" class="space-y-2">
                <h3 class="text-xs font-semibold uppercase tracking-wider opacity-60">
                  What-if · hand count
                </h3>
                <p class="text-xs opacity-60">
                  No audience in a dry run — assume an average to see its effect.
                </p>
                <form
                  :for={vd <- @participant_dims}
                  id={"whatif-#{vd.id}"}
                  phx-change="set_whatif"
                  class="flex items-center gap-2"
                >
                  <input type="hidden" name="value" value={vd.id} />
                  <span
                    class="w-24 shrink-0 truncate text-sm"
                    title={I18n.t!(vd.name, @locale, default: vd.key)}
                  >
                    {I18n.t!(vd.name, @locale, default: vd.key)}
                  </span>
                  <input
                    type="range"
                    name="mean"
                    min={elem(whatif_range(vd), 0)}
                    max={elem(whatif_range(vd), 1)}
                    step="0.1"
                    value={@whatif[vd.id] || whatif_mid(vd)}
                    class={["range range-xs min-w-0 flex-1", is_nil(@whatif[vd.id]) && "opacity-40"]}
                  />
                  <span
                    id={cell_id({:global, vd.id})}
                    class={["w-20 shrink-0 text-right text-sm tabular-nums", preview_classes()]}
                  >
                    <%= if mean = @whatif[vd.id] do %>
                      {step_face(vd, mean)}
                      <.board_value
                        value={mean}
                        change={@deltas[{:global, vd.id}]}
                        id={"#{cell_id({:global, vd.id})}-v#{@rev}"}
                      />
                    <% else %>
                      <span class="opacity-50">not set</span>
                    <% end %>
                  </span>
                  <button
                    type="button"
                    phx-click="clear_whatif"
                    phx-value-value={vd.id}
                    disabled={is_nil(@whatif[vd.id])}
                    class="btn btn-xs btn-ghost btn-square"
                    title="Clear — as if no tally was taken"
                  >
                    ✕
                  </button>
                </form>
              </section>

              <section :if={@endings != []} id="endings" class="space-y-2">
                <h3 class="text-xs font-semibold uppercase tracking-wider opacity-60">Endings</h3>
                <p class="text-xs opacity-60">
                  From the current board — recommendations only; the GM picks.
                </p>
                <ul class="space-y-1">
                  <li
                    :for={ending <- @endings}
                    id={"ending-#{ending.id}"}
                    class={[
                      "flex items-start gap-2 rounded-lg px-2.5 py-1.5 text-sm transition-colors",
                      ending_row(@ending_status[ending.id])
                    ]}
                  >
                    <span class="min-w-0 flex-1">
                      <span class="font-medium">{ending.key}</span>
                      <span class="opacity-70">
                        — {I18n.t!(ending.title, @locale, default: "—")}
                      </span>
                      <span
                        :if={ending.condition}
                        class="block truncate font-mono text-[11px] opacity-60"
                        title={ending.condition}
                      >
                        {ending.condition}
                      </span>
                    </span>
                    <span class={["badge badge-sm shrink-0", ending_badge(@ending_status[ending.id])]}>
                      {ending_text(@ending_status[ending.id])}
                    </span>
                  </li>
                </ul>
              </section>
            </div>
          </aside>
        </div>
      </div>

      <script :type={Phoenix.LiveView.ColocatedHook} name=".DryRun">
        // Scroll spy for the timeline list, and the hover preview: an option's
        // `data-preview` maps board element ids to the change clicking it
        // would make; we only set/clear `data-preview-delta` on those elements.
        export default {
          mounted() {
            this.board = document.getElementById("board-panel")
            this.el.addEventListener("scroll", () => {
              if (this.ticking) return
              this.ticking = true
              requestAnimationFrame(() => { this.ticking = false; this.spy() })
            }, { passive: true })
            const hover = e => this.preview(e.target.closest("[data-preview]"))
            this.el.addEventListener("mouseover", hover)
            this.el.addEventListener("focusin", hover)
            this.el.addEventListener("mouseleave", () => this.preview(null))
            this.el.addEventListener("focusout", () => this.preview(null))
            this.el.addEventListener("click", () => this.preview(null))
            this.spy()
          },
          updated() { this.spy() },
          spy() {
            const beats = this.el.querySelectorAll("[data-beat]")
            if (!beats.length) return
            const line = this.el.getBoundingClientRect().top + 56
            let active = beats[0].dataset.beat
            for (const beat of beats) {
              if (beat.getBoundingClientRect().top <= line) active = beat.dataset.beat
              else break
            }
            if (this.el.scrollTop + this.el.clientHeight >= this.el.scrollHeight - 2)
              active = beats[beats.length - 1].dataset.beat
            if (active === this.active) return
            this.active = active
            this.pushEvent("active_beat", { id: active })
            document.getElementById("beat-row-" + active)?.scrollIntoView({ block: "nearest" })
          },
          preview(button) {
            if (button === this.current) return
            for (const el of document.querySelectorAll("[data-preview-delta]"))
              delete el.dataset.previewDelta
            this.board?.classList.remove("previewing")
            this.current = button
            if (!button) return
            const changes = JSON.parse(button.dataset.preview || "{}")
            for (const [id, label] of Object.entries(changes)) {
              const el = document.getElementById(id)
              if (el) el.dataset.previewDelta = label
            }
            this.board?.classList.add("previewing")
          }
        }
      </script>
    </Layouts.app>
    """
  end

  attr :option, :map, required: true
  attr :selected, :boolean, required: true
  attr :locked, :boolean, required: true
  attr :preview, :string, default: nil
  attr :slot_value, :string, required: true
  attr :element_id, :string, required: true
  attr :locale, :string, required: true
  attr :value_index, :map, required: true
  attr :groups_index, :map, required: true

  defp sim_option(assigns) do
    ~H"""
    <button
      type="button"
      id={"option-#{@option.id}"}
      phx-click="toggle_option"
      phx-value-timeline_element={@element_id}
      phx-value-slot={@slot_value}
      phx-value-option={@option.id}
      data-preview={@preview}
      disabled={@locked and not @selected}
      class={[
        "btn btn-sm h-auto flex-col items-start gap-0.5 py-2 text-left normal-case",
        @selected && "btn-primary",
        (@locked and not @selected) && "btn-disabled opacity-60"
      ]}
    >
      <span class="flex items-center gap-1">
        <span :if={@option.outcome} class="badge badge-xs badge-ghost">{@option.outcome}</span>
        {@option.key}
        <span :for={l <- @option.labels} class={["badge badge-xs", label_class(l.color)]}>
          {l.icon || I18n.t!(l.name, @locale, default: "?")}
        </span>
      </span>
      <span class="text-xs font-normal opacity-70">
        {fmt_effects(@option.effects, @value_index, @groups_index, @locale)}
      </span>
      <span :if={@option.condition} class="text-xs font-normal font-mono opacity-60">
        {if @locked, do: "🔒", else: "✓"} {@option.condition}
      </span>
    </button>
    """
  end

  # A number on the board plus what the last click did to it. A changed value
  # gets a fresh id per change, so its flash animation replays every time.
  attr :value, :any, required: true
  attr :change, :any, default: nil
  attr :id, :string, required: true

  defp board_value(assigns) do
    ~H"""
    <span
      id={@change && @id}
      class={["rounded tabular-nums", @change && "animate-[board-flash_1.2s_ease-out]"]}
    >
      {fmt_num(@value)}<span class="in-[.previewing]:hidden"><.value_delta change={@change} /></span>
    </span>
    """
  end

  attr :progress, :any, required: true

  defp progress_mark(assigns) do
    {symbol, class} = progress_symbol(assigns.progress)
    assigns = assign(assigns, symbol: symbol, class: class)

    ~H"""
    <span class={["w-4 shrink-0 text-center text-sm", @class]}>{@symbol}</span>
    """
  end

  # `{slots, decided}` for one beat.
  defp progress_symbol({0, _}), do: {"·", "opacity-30"}
  defp progress_symbol({total, total}), do: {"✓", "text-success"}
  defp progress_symbol({_, 0}), do: {"○", "opacity-40"}
  defp progress_symbol(_), do: {"◐", "text-warning"}

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    case Authoring.get_scenario_for_user(id, socket.assigns.current_scope.user) do
      nil ->
        {:ok,
         socket |> put_flash(:error, "Scenario not found.") |> push_navigate(to: ~p"/scenarios")}

      {scenario, role} ->
        {:ok,
         socket
         |> assign(
           scenario: scenario,
           role: role,
           locale: scenario.source_locale,
           locales: Enum.uniq([scenario.source_locale | @locale_choices]),
           selections: %{},
           whatif: %{},
           deltas: %{},
           rev: 0,
           active_beat: nil,
           page_title:
             "Dry run — #{I18n.t!(scenario.name, scenario.source_locale, default: "Scenario")}"
         )
         |> load_definition()
         |> recompute()}
    end
  end

  @impl true
  def handle_event("set_locale", %{"locale" => locale}, socket) do
    if locale in socket.assigns.locales,
      do: {:noreply, assign(socket, :locale, locale)},
      else: {:noreply, socket}
  end

  def handle_event("active_beat", %{"id" => id}, socket) do
    {:noreply, assign(socket, :active_beat, id)}
  end

  def handle_event("reset", _params, socket) do
    {:noreply,
     socket |> assign(selections: %{}, whatif: %{}) |> recompute() |> assign(deltas: %{})}
  end

  def handle_event(
        "toggle_option",
        %{"timeline_element" => eid, "slot" => slot, "option" => oid},
        socket
      ) do
    selections = toggle(socket.assigns.selections, {eid, slot_term(slot)}, oid)
    {:noreply, change(socket, selections: selections)}
  end

  def handle_event("set_whatif", %{"value" => vid, "mean" => raw}, socket) do
    with %{input_scope: :per_participant} = vd <- socket.assigns.value_index[vid],
         {mean, _} <- Float.parse(raw) do
      {lo, hi} = whatif_range(vd)
      mean = mean |> max(lo) |> min(hi) |> Float.round(1)
      {:noreply, change(socket, whatif: Map.put(socket.assigns.whatif, vid, mean))}
    else
      _ -> {:noreply, socket}
    end
  end

  def handle_event("clear_whatif", %{"value" => vid}, socket) do
    {:noreply, change(socket, whatif: Map.delete(socket.assigns.whatif, vid))}
  end

  # Recompute after a change and remember what it did to the board.
  defp change(socket, changes) do
    before = board_snapshot(socket.assigns)
    socket = socket |> assign(changes) |> recompute()

    assign(socket,
      deltas: board_diff(before, board_snapshot(socket.assigns), socket.assigns),
      rev: socket.assigns.rev + 1
    )
  end

  defp toggle(selections, key, oid) do
    if selections[key] == oid,
      do: Map.delete(selections, key),
      else: Map.put(selections, key, oid)
  end

  # Election winners and sidequest outcomes use atom slots so they can never
  # collide with a group id.
  defp slot_term("winner"), do: :winner
  defp slot_term("outcome"), do: :outcome
  defp slot_term(group_id), do: group_id

  # ── Building the simulation ───────────────────────────────────────────

  defp load_definition(socket) do
    scenario = socket.assigns.scenario
    value_defs = Authoring.list_value_dimensions(scenario)
    groups = Authoring.list_groups(scenario)

    specs = Enum.map(value_defs, &Authoring.to_value_spec/1)
    group_ids = Enum.map(groups, & &1.id)

    initial =
      for g <- groups, iv <- Authoring.list_group_initial_values(g), reduce: %{} do
        acc ->
          Map.update(
            acc,
            iv.value_dimension_id,
            %{g.id => iv.initial},
            &Map.put(&1, g.id, iv.initial)
          )
      end

    timeline_elements =
      Authoring.list_timeline_elements(scenario)
      |> Enum.map(fn e -> %{timeline_element: e, options: Authoring.list_decision_options(e)} end)

    group_dims = Enum.filter(value_defs, &(&1.input_scope == :per_group))

    # The decisions a beat asks for: only groups that have something to pick.
    decision_slots =
      Map.new(timeline_elements, fn %{timeline_element: e, options: opts} ->
        slots =
          case e.kind do
            :event -> for g <- groups, options_for_group(opts, g.id) != [], do: g.id
            :election -> if opts == [], do: [], else: [:winner]
            :sidequest -> if opts == [], do: [], else: [:outcome]
          end

        {e.id, slots}
      end)

    assign(socket,
      value_defs: value_defs,
      group_dims: group_dims,
      participant_dims: Enum.filter(value_defs, &(&1.input_scope == :per_participant)),
      value_index: Map.new(value_defs, &{&1.id, &1}),
      groups: groups,
      groups_index: Map.new(groups, &{&1.id, &1}),
      timeline_elements: timeline_elements,
      endings: Authoring.list_endings(scenario),
      overall_index_bands: Authoring.list_overall_index_bands(scenario),
      per_group_ids: MapSet.new(group_dims, & &1.id),
      initial_sim: Sim.new(specs, group_ids, initial),
      decision_slots: decision_slots,
      total_slots: decision_slots |> Map.values() |> Enum.map(&length/1) |> Enum.sum()
    )
  end

  # Fold the current selections onto the fresh sim in timeline order, keeping
  # the state *before* each element for gate evaluation.
  defp recompute(socket) do
    %{
      selections: selections,
      value_defs: value_defs,
      endings: endings,
      decision_slots: decision_slots
    } = socket.assigns

    {sim, sims_before} = fold(socket.assigns, selections)
    locked = locked_options(socket.assigns.timeline_elements, sims_before, value_defs)
    globals = Sim.globals(sim)

    ending_status =
      Map.new(endings, fn ending ->
        {ending.id, ending_status(ending, global_context(value_defs, globals))}
      end)

    progress =
      Map.new(decision_slots, fn {eid, slots} ->
        {eid, {length(slots), Enum.count(slots, &Map.has_key?(selections, {eid, &1}))}}
      end)

    socket =
      assign(socket,
        sim: sim,
        globals: globals,
        locked: locked,
        ending_status: ending_status,
        progress: progress,
        decided: progress |> Map.values() |> Enum.map(&elem(&1, 1)) |> Enum.sum(),
        overall_index_score: overall_index(socket.assigns.scenario, value_defs, globals)
      )

    assign(socket, previews: previews(socket.assigns))
  end

  defp fold(assigns, selections) do
    %{
      initial_sim: sim0,
      whatif: whatif,
      timeline_elements: timeline_elements,
      groups: groups,
      per_group_ids: per_group_ids
    } = assigns

    sim0 =
      Enum.reduce(whatif, sim0, fn {vid, mean}, s -> Sim.record_tally(s, vid, %{mean => 1}) end)

    Enum.reduce(timeline_elements, {sim0, %{}}, fn %{timeline_element: e, options: opts},
                                                   {acc, before_map} ->
      before_map = Map.put(before_map, e.id, acc)

      acc =
        Enum.reduce(slots_for(e, groups), acc, fn slot, s ->
          with oid when not is_nil(oid) <- selections[{e.id, slot}],
               %{} = option <- Enum.find(opts, &(&1.id == oid)) do
            apply_option(s, option, per_group_ids)
          else
            _ -> s
          end
        end)

      {acc, before_map}
    end)
  end

  defp slots_for(%{kind: :event}, groups), do: Enum.map(groups, & &1.id)
  defp slots_for(%{kind: :election}, _groups), do: [:winner]
  defp slots_for(%{kind: :sidequest}, _groups), do: [:outcome]

  # An effect targets its explicit group (outcome matrices) or falls back to
  # the option's own deciding group (event options).
  defp apply_option(sim, %{group_id: own_group_id, effects: effects}, per_group_ids) do
    Enum.reduce(effects, sim, fn eff, acc ->
      target = eff.group_id || own_group_id

      if target && MapSet.member?(per_group_ids, eff.value_dimension_id),
        do: Sim.apply_effect(acc, eff.value_dimension_id, target, eff.delta),
        else: acc
    end)
  end

  # ── Board changes: what the last click did, what a click would do ─────

  defp board_snapshot(%{sim: sim, globals: globals, overall_index_score: index}),
    do: %{sim: sim, globals: globals, index: index}

  # `%{{:cell, vid, gid} | {:global, vid} | :index => delta}` for every board
  # number that differs between two snapshots.
  defp board_diff(a, b, %{group_dims: group_dims, groups: groups, value_defs: value_defs}) do
    cells =
      for vd <- group_dims,
          g <- groups,
          d = delta(Sim.get(a.sim, vd.id, g.id), Sim.get(b.sim, vd.id, g.id)),
          do: {{:cell, vd.id, g.id}, d}

    globals =
      for vd <- value_defs,
          d = delta(a.globals[vd.id], b.globals[vd.id]),
          do: {{:global, vd.id}, d}

    index = if d = delta(a.index, b.index), do: [{:index, d}], else: []

    Map.new(cells ++ globals ++ index)
  end

  defp delta(a, b) when is_number(a) and is_number(b) do
    # Below what the board shows (one decimal) is no visible change.
    d = b - a
    if abs(d) >= 0.05, do: d
  end

  defp delta(_a, _b), do: nil

  # For every clickable option: the board change its click would make (select
  # it, or deselect it if it's the current pick), as `data-preview` JSON.
  defp previews(assigns) do
    %{
      timeline_elements: timeline_elements,
      selections: selections,
      locked: locked,
      value_defs: value_defs,
      scenario: scenario
    } = assigns

    now = board_snapshot(assigns)

    for %{timeline_element: e, options: opts} <- timeline_elements,
        option <- opts,
        key = {e.id, option_slot(e, option)},
        selections[key] == option.id or not MapSet.member?(locked, option.id),
        into: %{} do
      {sim, _} = fold(assigns, toggle(selections, key, option.id))
      globals = Sim.globals(sim)

      after_click = %{
        sim: sim,
        globals: globals,
        index: overall_index(scenario, value_defs, globals)
      }

      changes =
        Map.new(board_diff(now, after_click, assigns), fn {k, d} -> {cell_id(k), fmt_delta(d)} end)

      {option.id, Jason.encode!(changes)}
    end
  end

  defp option_slot(%{kind: :event}, option), do: option.group_id
  defp option_slot(%{kind: :election}, _option), do: :winner
  defp option_slot(%{kind: :sidequest}, _option), do: :outcome

  defp cell_id({:cell, vid, gid}), do: "cell-#{vid}-#{gid}"
  defp cell_id({:global, vid}), do: "global-#{vid}"
  defp cell_id(:index), do: "overall-index"

  # ── What-if hand counts ───────────────────────────────────────────────

  # A per-participant value is counted on its steps' scale (1..N); without
  # steps, fall back to the value's own bounds.
  defp whatif_range(%{steps: [_ | _] = steps}) do
    positions = Enum.map(steps, & &1.position)
    {Enum.min(positions) * 1.0, Enum.max(positions) * 1.0}
  end

  defp whatif_range(vd), do: {(vd.min || 1) * 1.0, (vd.max || 5) * 1.0}

  defp whatif_mid(vd) do
    {lo, hi} = whatif_range(vd)
    Float.round((lo + hi) / 2, 1)
  end

  # The step emoji standing for a mean: steps are worst-to-best, Scale.label/4
  # wants best-to-worst. No steps yet -> nothing to show.
  defp step_face(%{steps: [_ | _] = steps}, mean) when is_number(mean) do
    emojis = steps |> Enum.map(& &1.emoji) |> Enum.reverse()
    Scale.label(mean, 1.0, length(steps) * 1.0, emojis)
  end

  defp step_face(_vd, _mean), do: ""

  # ── Gates ─────────────────────────────────────────────────────────────

  defp locked_options(timeline_elements, sims_before, value_defs) do
    for %{timeline_element: e, options: opts} <- timeline_elements,
        option <- opts,
        option.condition,
        gate_closed?(option, sims_before[e.id], value_defs),
        into: MapSet.new(),
        do: option.id
  end

  defp gate_closed?(option, sim_before, value_defs) do
    context = condition_context(option, sim_before, value_defs)

    case Condition.evaluate(option.condition, context) do
      {:ok, false} -> true
      # Fail-open: an unevaluable gate never blocks (the GM disposes anyway).
      _ -> false
    end
  end

  defp condition_context(option, sim, value_defs) do
    context = %{global: global_context(value_defs, Sim.globals(sim))}

    case option.group_id do
      nil ->
        context

      group_id ->
        self_values =
          Map.new(
            for vd <- value_defs, is_number(Sim.get(sim, vd.id, group_id)) do
              {vd.key, Sim.get(sim, vd.id, group_id)}
            end
          )

        Map.put(context, :self, self_values)
    end
  end

  defp global_context(value_defs, globals) do
    Map.new(for vd <- value_defs, is_number(globals[vd.id]), do: {vd.key, globals[vd.id]})
  end

  # ── Overall Index ─────────────────────────────────────────────────────
  # Same formula/gating as Scenex.Play.overall_index/1, over this
  # sandbox's own sim instead of a live session's.

  defp overall_index(scenario, value_defs, globals) do
    with formula when is_binary(formula) <- scenario.overall_index_formula,
         min when is_number(min) <- scenario.overall_index_min,
         max when is_number(max) <- scenario.overall_index_max do
      case Index.evaluate(formula, global_context(value_defs, globals)) do
        {:ok, score} -> score
        _ -> nil
      end
    else
      _ -> nil
    end
  end

  defp overall_index_label(scenario, locale),
    do: I18n.t!(scenario.overall_index_name, locale, default: "Overall Index")

  # The precise current band — `bands` is worst-to-best (position ascending,
  # how they're authored); Scale.label/4 wants best-to-worst.
  defp overall_index_band_label(score, scenario, bands, locale) do
    labels = bands |> Enum.reverse() |> Enum.map(&I18n.t!(&1.name, locale, default: "—"))
    Scale.label(score, scenario.overall_index_min, scenario.overall_index_max, labels)
  end

  # ── Endings ───────────────────────────────────────────────────────────

  defp ending_status(%{condition: nil}, _global_context), do: :open

  defp ending_status(%{condition: condition}, global_context) do
    case Condition.evaluate(condition, %{global: global_context}) do
      {:ok, true} -> :recommended
      {:ok, false} -> :not_matching
      {:error, _} -> :open
    end
  end

  defp ending_row(:recommended), do: "bg-success/10 ring-1 ring-success/40"
  defp ending_row(:not_matching), do: "bg-base-200 opacity-50"
  defp ending_row(_), do: "bg-base-200"

  defp ending_badge(:recommended), do: "badge-success"
  defp ending_badge(_), do: "badge-ghost"

  defp ending_text(:recommended), do: "recommended"
  defp ending_text(:not_matching), do: "not matching"
  defp ending_text(_), do: "no condition"

  # ── View helpers ──────────────────────────────────────────────────────

  defp progress_text({0, _}), do: "nothing to decide"
  defp progress_text({total, done}), do: "#{done}/#{total}"

  defp options_for_group(options, group_id),
    do: Enum.filter(options, &(&1.group_id == group_id))

  defp cell_class(sim, vd, group_id) do
    value = Sim.get(sim, vd.id, group_id)

    cond do
      is_nil(value) -> "opacity-40"
      not is_nil(vd.max) and value >= vd.max -> "text-warning font-semibold"
      not is_nil(vd.min) and value <= vd.min -> "text-error font-semibold"
      true -> ""
    end
  end

  defp fmt_num(nil), do: "—"
  defp fmt_num(n) when is_float(n), do: format_float(Float.round(n, 1))
  defp fmt_num(n), do: to_string(n)

  defp format_float(f) do
    if f == trunc(f), do: Integer.to_string(trunc(f)), else: Float.to_string(f)
  end

  defp fmt_delta(d) when d > 0, do: "+" <> fmt_num(d * 1.0)
  defp fmt_delta(d), do: "−" <> fmt_num(abs(d) * 1.0)

  defp fmt_effects([], _value_index, _groups_index, _locale), do: "no effect"

  defp fmt_effects(effects, value_index, groups_index, locale) do
    Enum.map_join(effects, ", ", fn e ->
      name =
        case value_index[e.value_dimension_id] do
          nil -> "?"
          vd -> I18n.t!(vd.name, locale, default: vd.key)
        end

      prefix =
        case e.group_id && groups_index[e.group_id] do
          nil -> ""
          g -> I18n.t!(g.name, locale, default: g.key) <> ": "
        end

      sign = if e.delta >= 0, do: "+", else: ""
      "#{prefix}#{name} #{sign}#{format_float(e.delta * 1.0)}"
    end)
  end

  defp label_class(:neutral), do: "badge-neutral"
  defp label_class(:primary), do: "badge-primary"
  defp label_class(:secondary), do: "badge-secondary"
  defp label_class(:accent), do: "badge-accent"
  defp label_class(:info), do: "badge-info"
  defp label_class(:success), do: "badge-success"
  defp label_class(:warning), do: "badge-warning"
  defp label_class(:error), do: "badge-error"
  defp label_class(_), do: "badge-neutral"
end
