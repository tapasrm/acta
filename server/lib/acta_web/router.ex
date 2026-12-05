defmodule ActaWeb.Router do
  use ActaWeb, :router

  pipeline :api do
    plug :accepts, ["json"]
    plug OpenApiSpex.Plug.PutApiSpec, module: ActaWeb.ApiSpec
  end

  scope "/", ActaWeb do
    pipe_through :api

    get "/healthz", HealthController, :healthz
  end

  scope "/" do
    pipe_through :api

    get "/openapi.json", OpenApiSpex.Plug.RenderSpec, []
  end
end
