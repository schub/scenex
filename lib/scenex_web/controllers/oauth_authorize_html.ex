defmodule ScenexWeb.OAuthAuthorizeHTML do
  @moduledoc "Templates for `ScenexWeb.OAuthAuthorizeController`."
  use ScenexWeb, :html

  @levels [none: "No access", read: "Read", write: "Write"]

  defp levels, do: @levels

  def new(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope}>
      <div class="mx-auto max-w-2xl space-y-6">
        <.header>
          {if @reconnect?,
            do: "Reconnect #{@client.client_name}?",
            else: "Connect #{@client.client_name}?"}
          <:subtitle>
            <strong>{@client.client_name}</strong>
            will act as you ({@current_scope.user.email}) on the scenarios you allow below — never
            more than you may do yourself. Afterwards you'll go back to <strong>{@redirect_host}</strong>.
          </:subtitle>
        </.header>

        <.form
          for={@form}
          id="consent-form"
          action={~p"/oauth/authorize"}
          method="post"
          class="space-y-6"
        >
          <input
            :for={{name, value} <- @form.params}
            type="hidden"
            name={"oauth[#{name}]"}
            value={value}
          />

          <section class="rounded-box border border-base-300 bg-base-100">
            <p :if={@scenarios == []} class="p-5 text-sm opacity-60">
              You have no scenarios yet — allow creating new ones below, or add access later.
            </p>
            <table :if={@scenarios != []} class="table">
              <thead>
                <tr>
                  <th>Scenario</th>
                  <th class="text-right">Access</th>
                </tr>
              </thead>
              <tbody>
                <tr :for={{scenario, own} <- @scenarios} id={"consent-#{scenario.id}"}>
                  <td>
                    <span class="font-medium">
                      {Scenex.I18n.t!(scenario.name, scenario.source_locale, default: scenario.key)}
                    </span>
                    <span :if={own == :read} class="ml-1 text-xs opacity-50">
                      (you can only view it)
                    </span>
                  </td>
                  <td class="text-right">
                    <div class="join">
                      <input
                        :for={{level, label} <- levels()}
                        type="radio"
                        name={"grants[#{scenario.id}]"}
                        value={level}
                        aria-label={label}
                        checked={Map.get(@grants, scenario.id, :none) == level}
                        disabled={level == :write and own != :write}
                        class="btn btn-xs join-item"
                      />
                    </div>
                  </td>
                </tr>
              </tbody>
            </table>
          </section>

          <label class="flex cursor-pointer items-center gap-2 text-sm">
            <input type="hidden" name="may_create" value="false" />
            <input
              type="checkbox"
              name="may_create"
              value="true"
              checked={@may_create}
              class="checkbox checkbox-sm"
            /> May create new scenarios (it may then edit the ones it creates)
          </label>

          <p class="text-sm opacity-70">
            You can change or revoke this any time under <.link
              navigate={~p"/users/settings/connections"}
              class="link"
            >Connected apps</.link>.
          </p>

          <div class="flex justify-end gap-2">
            <button type="submit" name="decision" value="deny" class="btn btn-ghost">Cancel</button>
            <button type="submit" name="decision" value="allow" class="btn btn-primary">Allow</button>
          </div>
        </.form>
      </div>
    </Layouts.app>
    """
  end

  def error(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope}>
      <div class="mx-auto max-w-xl">
        <.header>
          Can't connect this app
          <:subtitle>{@message}</:subtitle>
        </.header>
      </div>
    </Layouts.app>
    """
  end
end
