defmodule ActaWeb.HealthController do
  use ActaWeb, :controller

  def healthz(conn, _params) do
    if Acta.Health.db_ok?() do
      json(conn, %{status: "ok"})
    else
      conn
      |> put_status(503)
      |> json(%{status: "error"})
    end
  end
end
