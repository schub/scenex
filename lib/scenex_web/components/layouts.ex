defmodule ScenexWeb.Layouts do
  @moduledoc """
  This module holds layouts and related functionality
  used by your application.
  """
  use ScenexWeb, :html

  # Embed all files in layouts/* within this module.
  # The default root.html.heex file contains the HTML
  # skeleton of your application, namely HTML headers
  # and other static content.
  embed_templates "layouts/*"

  @doc """
  Renders your app layout.

  This function is typically invoked from every template,
  and it often contains your application menu, sidebar,
  or similar.

  ## Examples

      <Layouts.app flash={@flash}>
        <h1>Content</h1>
      </Layouts.app>

  """
  attr :flash, :map, required: true, doc: "the map of flash messages"

  attr :current_scope, :map,
    default: nil,
    doc: "the current [scope](https://hexdocs.pm/phoenix/scopes.html)"

  attr :fill, :boolean,
    default: false,
    doc: "exactly fill the viewport: the page never scrolls, the content manages its own"

  slot :inner_block, required: true

  def app(%{fill: true} = assigns) do
    ~H"""
    <div class="flex h-dvh flex-col">
      <.app_navbar current_scope={@current_scope} />
      <main class="min-h-0 flex-1 px-4 pb-4 sm:px-6 lg:px-8">
        {render_slot(@inner_block)}
      </main>
    </div>

    <.flash_group flash={@flash} />
    """
  end

  def app(assigns) do
    ~H"""
    <.app_navbar current_scope={@current_scope} />

    <main class="px-4 py-8 sm:px-6 lg:px-8">
      <div class="space-y-4">
        {render_slot(@inner_block)}
      </div>
    </main>

    <.flash_group flash={@flash} />
    """
  end

  attr :current_scope, :map, default: nil

  defp app_navbar(assigns) do
    ~H"""
    <header class="navbar shrink-0 px-4 sm:px-6 lg:px-8">
      <div class="flex-1">
        <a href="/" class="flex w-fit items-center gap-2">
          <span class="text-lg font-semibold">Scenex</span>
        </a>
      </div>
      <div class="flex-none flex items-center gap-4">
        <ul class="menu menu-horizontal items-center gap-2 px-0 text-sm">
          <%= if @current_scope do %>
            <li class="hidden opacity-60 sm:flex">{@current_scope.user.email}</li>
            <li><.link href={~p"/users/settings/connections"}>Connected apps</.link></li>
            <li><.link href={~p"/users/settings"}>Settings</.link></li>
            <li><.link href={~p"/users/log-out"} method="delete">Log out</.link></li>
          <% else %>
            <li><.link href={~p"/users/log-in"}>Log in</.link></li>
          <% end %>
        </ul>
        <.theme_toggle />
      </div>
    </header>
    """
  end

  @doc """
  Lean layout for token-access play screens (group tables, projected display):
  no account chrome — just a quiet brand mark and the theme toggle — and the
  full width of the screen. `header={false}` drops even that (the projected
  scoreboard wants zero chrome on the wall; it still gets dark/light from
  the system preference, same as everywhere else — just no manual toggle).
  `full_bleed={true}` also drops the padded `<main>` wrapper entirely, for
  content that must reach every screen edge (a full-screen scoreboard page)
  — otherwise its own padding stacks on top of whatever the content does.
  """
  attr :flash, :map, required: true, doc: "the map of flash messages"
  attr :header, :boolean, default: true
  attr :full_bleed, :boolean, default: false

  slot :inner_block, required: true

  def play(assigns) do
    ~H"""
    <header :if={@header} class="navbar min-h-0 px-4 py-2 sm:px-6">
      <div class="flex-1">
        <span class="text-sm font-semibold opacity-50">Scenex</span>
      </div>
      <div class="flex-none">
        <.theme_toggle />
      </div>
    </header>

    <main :if={not @full_bleed} class="px-4 pb-12 sm:px-6">
      <div class="space-y-4">
        {render_slot(@inner_block)}
      </div>
    </main>

    <div :if={@full_bleed} class="contents">{render_slot(@inner_block)}</div>

    <.flash_group flash={@flash} />
    """
  end

  @doc """
  Shows the flash group with standard titles and content.

  ## Examples

      <.flash_group flash={@flash} />
  """
  attr :flash, :map, required: true, doc: "the map of flash messages"
  attr :id, :string, default: "flash-group", doc: "the optional id of flash container"

  def flash_group(assigns) do
    ~H"""
    <div id={@id} aria-live="polite">
      <.flash kind={:info} flash={@flash} auto_dismiss />
      <.flash kind={:error} flash={@flash} auto_dismiss />

      <.flash
        id="client-error"
        kind={:error}
        title={gettext("We can't find the internet")}
        phx-disconnected={show(".phx-client-error #client-error") |> JS.remove_attribute("hidden")}
        phx-connected={hide("#client-error") |> JS.set_attribute({"hidden", ""})}
        hidden
      >
        {gettext("Attempting to reconnect")}
        <.icon name="hero-arrow-path" class="ml-1 size-3 motion-safe:animate-spin" />
      </.flash>

      <.flash
        id="server-error"
        kind={:error}
        title={gettext("Something went wrong!")}
        phx-disconnected={show(".phx-server-error #server-error") |> JS.remove_attribute("hidden")}
        phx-connected={hide("#server-error") |> JS.set_attribute({"hidden", ""})}
        hidden
      >
        {gettext("Attempting to reconnect")}
        <.icon name="hero-arrow-path" class="ml-1 size-3 motion-safe:animate-spin" />
      </.flash>
    </div>
    """
  end

  @doc """
  Provides dark vs light theme toggle based on themes defined in app.css.

  See <head> in root.html.heex which applies the theme before page load.
  """
  def theme_toggle(assigns) do
    ~H"""
    <div class="card relative flex flex-row items-center border-2 border-base-300 bg-base-300 rounded-full">
      <div class="absolute w-1/3 h-full rounded-full border-1 border-base-200 bg-base-100 brightness-200 left-0 [[data-theme=light]_&]:left-1/3 [[data-theme=dark]_&]:left-2/3 transition-[left]" />

      <button
        class="flex p-2 cursor-pointer w-1/3"
        phx-click={JS.dispatch("phx:set-theme")}
        data-phx-theme="system"
      >
        <.icon name="hero-computer-desktop-micro" class="size-4 opacity-75 hover:opacity-100" />
      </button>

      <button
        class="flex p-2 cursor-pointer w-1/3"
        phx-click={JS.dispatch("phx:set-theme")}
        data-phx-theme="light"
      >
        <.icon name="hero-sun-micro" class="size-4 opacity-75 hover:opacity-100" />
      </button>

      <button
        class="flex p-2 cursor-pointer w-1/3"
        phx-click={JS.dispatch("phx:set-theme")}
        data-phx-theme="dark"
      >
        <.icon name="hero-moon-micro" class="size-4 opacity-75 hover:opacity-100" />
      </button>
    </div>
    """
  end
end
