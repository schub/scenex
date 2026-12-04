defmodule ScenexWeb.UserLive.Connections do
  @moduledoc """
  Settings → Connected apps (ADR 0027): the user's agent connections and
  what each may do. Create a personal access token (shown once), set each
  scenario to no access / read / write per connection, allow creating new
  scenarios, revoke. Every change goes through `Scenex.Connections` and
  takes effect on the connection's next call — no reconnect.

  Creating a token mints a credential, so it needs a recent login (sudo
  mode, as for changing email or password); viewing, narrowing, widening
  and revoking don't.
  """
  use ScenexWeb, :live_view

  alias Scenex.{Accounts, Connections}

  @levels [none: "No access", read: "Read", write: "Write"]

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope}>
      <div class="mx-auto max-w-4xl space-y-8">
        <.header>
          Connected apps
          <:subtitle>
            Agents such as Claude can read and edit your scenarios through Scenex's MCP server.
            Each connection sees only the scenarios you allow here — never more than you may
            do yourself.
          </:subtitle>
        </.header>

        <%!-- New token --%>
        <section id="new-token" class="rounded-box border border-base-300 bg-base-100 p-5">
          <h2 class="font-semibold">New access token</h2>
          <p class="mt-1 text-sm opacity-70">
            For Claude Code, Cursor or scripts. Give it a name you'll recognise later.
          </p>
          <.form
            for={@token_form}
            id="token-form"
            phx-submit="create_token"
            class="mt-4 flex flex-wrap items-end gap-x-4 gap-y-2"
          >
            <div class="min-w-56 flex-1">
              <%!-- A fresh id per token empties the field after each one. --%>
              <.input
                field={@token_form[:name]}
                id={"connection_name_#{@tokens_created}"}
                label="Name"
                placeholder="e.g. Claude Code on my laptop"
                required
              />
            </div>
            <label class="mb-4 flex cursor-pointer items-center gap-2 text-sm">
              <input
                type="checkbox"
                name="connection[may_create]"
                value="true"
                class="checkbox checkbox-sm"
              /> May create new scenarios
            </label>
            <.button class="btn btn-primary mb-4" phx-disable-with="Creating…">
              Create token
            </.button>
          </.form>

          <div :if={@new_token} id="new-token-shown" class="alert alert-success mt-2 block space-y-3">
            <p class="font-semibold">
              Copy the token now — Scenex shows it only this once.
            </p>
            <div class="grid w-full grid-cols-[minmax(0,1fr)_auto] gap-2">
              <input
                id="token-value"
                type="text"
                readonly
                value={@new_token}
                phx-hook=".SelectAll"
                class="input input-sm w-full bg-base-100 font-mono text-base-content"
              />
              <button
                type="button"
                id="copy-token"
                phx-click={JS.dispatch("scenex:copy", to: "#token-value")}
                class="btn btn-sm"
              >
                Copy
              </button>
            </div>
            <p class="text-sm">
              Then choose below which scenarios it may use — a new token sees none.
              To connect Claude Code:
            </p>
            <pre class="whitespace-pre-wrap break-all rounded bg-base-100 p-2 text-xs text-base-content"><code>{claude_code_command(@mcp_url, @new_token)}</code></pre>
          </div>
        </section>

        <%!-- Connections --%>
        <section id="connections" class="space-y-4">
          <p
            :if={@connections == []}
            class="rounded-box border border-dashed border-base-300 p-8 text-center text-sm opacity-60"
          >
            No connected apps yet.
          </p>

          <article
            :for={c <- @connections}
            id={"connection-#{c.id}"}
            class="rounded-box border border-base-300 bg-base-100"
          >
            <header class="flex flex-wrap items-center gap-x-3 gap-y-2 border-b border-base-200 px-5 py-3">
              <h3 class="font-semibold">{c.name}</h3>
              <span class="badge badge-sm badge-ghost">
                {if c.kind == :token, do: "Access token", else: "App"}
              </span>
              <code :if={c.token_prefix} class="text-xs opacity-60">{c.token_prefix}…</code>
              <span class="text-xs opacity-60">
                Created {fmt_date(c.inserted_at)} · {last_used(c.last_used_at)}
              </span>
              <button
                type="button"
                id={"revoke-#{c.id}"}
                phx-click="revoke"
                phx-value-id={c.id}
                data-confirm={"Revoke #{c.name}? It stops working immediately."}
                class="btn btn-sm btn-error btn-soft ml-auto"
              >
                Revoke
              </button>
            </header>

            <div class="space-y-3 px-5 py-4">
              <label class="flex cursor-pointer items-center gap-2 text-sm">
                <input
                  type="checkbox"
                  id={"may-create-#{c.id}"}
                  checked={c.may_create}
                  phx-click="toggle_may_create"
                  phx-value-id={c.id}
                  class="toggle toggle-sm toggle-primary"
                /> May create new scenarios
              </label>

              <p :if={@scenarios == []} class="text-sm opacity-60">
                You have no scenarios yet.
              </p>
              <table :if={@scenarios != []} class="table table-sm">
                <thead>
                  <tr>
                    <th>Scenario</th>
                    <th class="text-right">Access</th>
                  </tr>
                </thead>
                <tbody>
                  <tr :for={{scenario, own} <- @scenarios}>
                    <td>
                      <span class="font-medium">
                        {Scenex.I18n.t!(scenario.name, scenario.source_locale, default: scenario.key)}
                      </span>
                      <span :if={own == :read} class="ml-1 text-xs opacity-50">
                        (you can only view it)
                      </span>
                    </td>
                    <td class="text-right">
                      <div class="join" id={"grant-#{c.id}-#{scenario.id}"}>
                        <button
                          :for={{level, label} <- levels()}
                          type="button"
                          phx-click="set_grant"
                          phx-value-connection={c.id}
                          phx-value-scenario={scenario.id}
                          phx-value-level={level}
                          disabled={level == :write and own != :write}
                          title={
                            if level == :write and own != :write,
                              do: "You can only view this scenario yourself"
                          }
                          class={[
                            "btn btn-xs join-item",
                            grant(c, scenario) == level && "btn-primary"
                          ]}
                        >
                          {label}
                        </button>
                      </div>
                    </td>
                  </tr>
                </tbody>
              </table>
            </div>
          </article>
        </section>
      </div>

      <script :type={Phoenix.LiveView.ColocatedHook} name=".SelectAll">
        // Select the token on focus; the Copy button uses the clipboard where the
        // browser allows it (https or localhost) and falls back to selecting.
        export default {
          mounted() {
            this.el.addEventListener("focus", () => this.el.select())
            this.el.addEventListener("scenex:copy", () => {
              this.el.select()
              if (navigator.clipboard) navigator.clipboard.writeText(this.el.value)
              else document.execCommand("copy")
            })
          }
        }
      </script>
    </Layouts.app>
    """
  end

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(
       page_title: "Connected apps",
       new_token: nil,
       tokens_created: 0,
       mcp_url: mcp_url(socket)
     )
     |> assign_token_form()
     |> load()}
  end

  @impl true
  def handle_event("create_token", %{"connection" => params}, socket) do
    scope = socket.assigns.current_scope

    if Accounts.sudo_mode?(scope.user, -10) do
      case Connections.create_token(scope, params) do
        {:ok, token, _connection} ->
          {:noreply,
           socket
           |> assign(new_token: token, tokens_created: socket.assigns.tokens_created + 1)
           |> assign_token_form()
           |> load()}

        {:error, changeset} ->
          {:noreply, assign(socket, token_form: to_form(changeset, as: :connection))}
      end
    else
      {:noreply,
       socket
       |> put_flash(:error, "For your security, log in again before creating a token.")
       |> redirect(to: ~p"/users/log-in")}
    end
  end

  def handle_event(
        "set_grant",
        %{"connection" => cid, "scenario" => sid, "level" => level},
        socket
      ) do
    scope = socket.assigns.current_scope

    with %{} = connection <- Connections.get_connection(scope, cid),
         {scenario, _own} <- Enum.find(socket.assigns.scenarios, fn {s, _} -> s.id == sid end),
         level when level in [:none, :read, :write] <- level_atom(level),
         {:ok, _} <- Connections.set_grant(scope, connection, scenario, level) do
      {:noreply, load(socket)}
    else
      {:error, :exceeds_role} ->
        {:noreply,
         put_flash(socket, :error, "You can't give more access than you have yourself.")}

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event("toggle_may_create", %{"id" => id}, socket) do
    scope = socket.assigns.current_scope

    with %{} = connection <- Connections.get_connection(scope, id),
         {:ok, _} <-
           Connections.update_connection(scope, connection, %{may_create: !connection.may_create}) do
      {:noreply, load(socket)}
    else
      _ -> {:noreply, socket}
    end
  end

  def handle_event("revoke", %{"id" => id}, socket) do
    scope = socket.assigns.current_scope

    with %{} = connection <- Connections.get_connection(scope, id),
         {:ok, _} <- Connections.delete_connection(scope, connection) do
      {:noreply,
       socket
       |> put_flash(:info, "#{connection.name} is revoked.")
       |> assign(new_token: nil)
       |> load()}
    else
      _ -> {:noreply, socket}
    end
  end

  defp load(socket) do
    scope = socket.assigns.current_scope

    assign(socket,
      connections: Connections.list_connections(scope),
      scenarios:
        scope
        |> Connections.list_scenarios()
        |> Enum.sort_by(fn {s, _} ->
          String.downcase(Scenex.I18n.t!(s.name, s.source_locale, default: s.key))
        end)
    )
  end

  defp assign_token_form(socket),
    do:
      assign(socket,
        token_form:
          to_form(Connections.change_connection(%Connections.Connection{}), as: :connection)
      )

  defp levels, do: @levels

  defp level_atom(level),
    do: Enum.find_value(@levels, fn {atom, _} -> to_string(atom) == level && atom end)

  defp grant(connection, scenario) do
    Enum.find_value(connection.grants, :none, &(&1.scenario_id == scenario.id && &1.level))
  end

  defp claude_code_command(url, token) do
    ~s(claude mcp add --transport http scenex #{url} --header "Authorization: Bearer #{token}")
  end

  # The address the user reached Scenex at (e.g. fisher.orb.local in
  # development), falling back to the endpoint's configured URL.
  defp mcp_url(%{host_uri: %URI{} = uri}), do: URI.to_string(%{uri | path: "/mcp"})
  defp mcp_url(_socket), do: ScenexWeb.Endpoint.url() <> "/mcp"

  defp fmt_date(datetime), do: Calendar.strftime(datetime, "%-d %b %Y")

  defp last_used(nil), do: "never used"

  defp last_used(at) do
    seconds = DateTime.diff(DateTime.utc_now(), at)

    cond do
      seconds < 120 -> "last used just now"
      seconds < 3600 -> "last used #{div(seconds, 60)} min ago"
      seconds < 86_400 -> "last used #{div(seconds, 3600)} h ago"
      true -> "last used #{fmt_date(at)}"
    end
  end
end
