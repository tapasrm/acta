defmodule ActaWeb.HealthzTest do
  use ActaWeb.ConnCase, async: true

  test "GET /healthz returns 200 and ok when the database answers", %{conn: conn} do
    conn = get(conn, "/healthz")
    assert conn.status == 200
    assert json_response(conn, 200) == %{"status" => "ok"}
  end

  test "GET /healthz returns 503 when the database is unreachable", %{conn: conn} do
    start_supervised!(Acta.TestUnreachableRepo)
    Application.put_env(:acta, :health_repo, Acta.TestUnreachableRepo)
    on_exit(fn -> Application.delete_env(:acta, :health_repo) end)

    conn = get(conn, "/healthz")
    assert conn.status == 503
    assert json_response(conn, 503) == %{"status" => "error"}
  end
end
