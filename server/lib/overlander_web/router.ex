defmodule OverlanderWeb.Router do
  use OverlanderWeb, :router

  import OverlanderWeb.UserAuth,
    only: [fetch_current_scope: 2, require_owner: 2, store_return_to: 2]

  pipeline :browser do
    plug :accepts, ["html"]
    plug :fetch_session
    plug :fetch_live_flash
    plug :put_root_layout, html: {OverlanderWeb.Layouts, :root}
    plug :protect_from_forgery
    plug :put_secure_browser_headers
    plug :fetch_current_scope
    plug OverlanderWeb.Locale
  end

  pipeline :api do
    plug :accepts, ["json"]
  end

  scope "/", OverlanderWeb do
    pipe_through :browser

    get "/session/new", SessionController, :create
    delete "/session", SessionController, :delete

    live_session :guest, on_mount: [{OverlanderWeb.UserAuth, :redirect_if_authenticated}] do
      live "/sign-in", LoginLive
    end

    live_session :invite, on_mount: [{OverlanderWeb.UserAuth, :mount_current_scope}] do
      live "/invite/:token", InviteLive
    end

    live_session :signed_in, on_mount: [{OverlanderWeb.UserAuth, :require_authenticated}] do
      live "/", HomeLive
      live "/account", AccountLive
    end

    live_session :owner, on_mount: [{OverlanderWeb.UserAuth, :require_owner}] do
      live "/today", TodayLive
      live "/health", HealthLive
      live "/alerts", AlertsLive
      live "/people", PeopleLive
      live "/trips", TripLive.Index
      live "/trips/plan", TripLive.Plan

      # A link shared from the phone (#105) comes back after the sign-in.
      scope "/" do
        pipe_through :store_return_to
        live "/trips/share", TripLive.Share
      end

      live "/trips/:id", TripLive.Show
      live "/trips/:id/history", TripLive.History
    end
  end

  scope "/", OverlanderWeb do
    pipe_through [:browser, :require_owner]

    get "/trips/:id/export", TripExportController, :show
  end

  # Phone location feed (Overland app). Authenticated by a revocable ingest token.
  scope "/api", OverlanderWeb do
    pipe_through :api

    post "/overland", OverlandController, :create
  end

  # Enable LiveDashboard in development
  if Application.compile_env(:overlander, :dev_routes) do
    # If you want to use the LiveDashboard in production, you should put
    # it behind authentication and allow only admins to access it.
    # If your application does not have an admins-only section yet,
    # you can use Plug.BasicAuth to set up some basic authentication
    # as long as you are also using SSL (which you should anyway).
    import Phoenix.LiveDashboard.Router

    scope "/dev" do
      pipe_through :browser

      live_dashboard "/dashboard", metrics: OverlanderWeb.Telemetry
    end
  end
end
