defmodule ScenexWeb.Router do
  use ScenexWeb, :router

  import ScenexWeb.UserAuth

  pipeline :browser do
    plug :accepts, ["html"]
    plug :fetch_session
    plug :fetch_live_flash
    plug :put_root_layout, html: {ScenexWeb.Layouts, :root}
    plug :protect_from_forgery
    plug :put_secure_browser_headers
    plug :fetch_current_scope_for_user
  end

  pipeline :api do
    plug :accepts, ["json"]
  end

  scope "/", ScenexWeb do
    pipe_through :browser

    # Public media: the unguessable id is the access token (like play QRs).
    get "/media/:id/:filename", MediaController, :show
    # The tutorial video and captions (not in git; see ScenexWeb.Tutorial).
    get "/tutorial/:file", TutorialController, :show

    live_session :home,
      on_mount: [{ScenexWeb.UserAuth, :mount_current_scope}] do
      live "/", HomeLive, :index
      live "/tutorial", TutorialLive, :index
    end
  end

  # Machine endpoints (ADR 0027): bearer tokens or client credentials, no
  # session, no CSRF, open CORS.
  pipeline :machine do
    plug ScenexWeb.Plugs.CORS
  end

  # MCP endpoint for agents — see ScenexWeb.MCPController.
  scope "/mcp", ScenexWeb do
    pipe_through :machine

    post "/", MCPController, :handle
    get "/", MCPController, :method_not_allowed
    delete "/", MCPController, :method_not_allowed
    options "/", OAuthController, :preflight
  end

  # OAuth discovery, registration and tokens — see ScenexWeb.OAuthController.
  scope "/", ScenexWeb do
    pipe_through :machine

    get "/.well-known/oauth-protected-resource", OAuthController, :protected_resource
    get "/.well-known/oauth-protected-resource/mcp", OAuthController, :protected_resource
    get "/.well-known/oauth-authorization-server", OAuthController, :authorization_server
    options "/.well-known/*path", OAuthController, :preflight

    post "/oauth/register", OAuthController, :register
    post "/oauth/token", OAuthController, :token
    options "/oauth/register", OAuthController, :preflight
    options "/oauth/token", OAuthController, :preflight
  end

  # Other scopes may use custom stacks.
  # scope "/api", ScenexWeb do
  #   pipe_through :api
  # end

  # Enable LiveDashboard and Swoosh mailbox preview in development
  if Application.compile_env(:scenex, :dev_routes) do
    # If you want to use the LiveDashboard in production, you should put
    # it behind authentication and allow only admins to access it.
    # If your application does not have an admins-only section yet,
    # you can use Plug.BasicAuth to set up some basic authentication
    # as long as you are also using SSL (which you should anyway).
    import Phoenix.LiveDashboard.Router

    scope "/dev" do
      pipe_through :browser

      live_dashboard "/dashboard", metrics: ScenexWeb.Telemetry
      forward "/mailbox", Plug.Swoosh.MailboxPreview
    end
  end

  ## Authentication routes

  scope "/", ScenexWeb do
    pipe_through [:browser, :require_authenticated_user]

    live_session :require_authenticated_user,
      on_mount: [{ScenexWeb.UserAuth, :require_authenticated}] do
      live "/users/settings", UserLive.Settings, :edit
      live "/users/settings/confirm-email/:token", UserLive.Settings, :confirm_email
      live "/users/settings/connections", UserLive.Connections, :index

      live "/scenarios", ScenarioLive.Index, :index
      live "/scenarios/:id", ScenarioLive.Show, :show
      live "/scenarios/:id/simulate", ScenarioLive.Simulate, :show
      live "/scenarios/:id/sessions", SessionLive.Index, :index
      live "/sessions/:id/console/old", SessionLive.Console, :show
      live "/sessions/:id/console", SessionLive.ConsoleNext, :show
    end

    # Legacy URL from when the redesigned console lived at /console/new.
    get "/sessions/:id/console/new", SessionConsoleRedirectController, :to_console
    get "/sessions/:id/qr_codes.pdf", SessionQrPdfController, :download
    # OAuth consent (ADR 0027) — see ScenexWeb.OAuthAuthorizeController.
    get "/oauth/authorize", OAuthAuthorizeController, :new
    post "/oauth/authorize", OAuthAuthorizeController, :create
    post "/users/update-password", UserSessionController, :update_password
  end

  scope "/", ScenexWeb do
    pipe_through [:browser]

    # Token access (QR codes) — no accounts, no login. The token IS the scope.
    live_session :play_access,
      on_mount: [{ScenexWeb.UserAuth, :mount_current_scope}] do
      live "/play/:token", PlayLive.Group, :show
      live "/display/:token", PlayLive.Display, :show
    end

    live_session :current_user,
      on_mount: [{ScenexWeb.UserAuth, :mount_current_scope}] do
      live "/users/register", UserLive.Registration, :new
      live "/users/log-in", UserLive.Login, :new
      live "/users/log-in/:token", UserLive.Confirmation, :new
      live "/invites/:token", UserLive.AcceptInvite, :new
    end

    post "/users/log-in", UserSessionController, :create
    delete "/users/log-out", UserSessionController, :delete
  end
end
