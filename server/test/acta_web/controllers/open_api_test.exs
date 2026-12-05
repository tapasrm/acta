defmodule ActaWeb.OpenApiTest do
  use ActaWeb.ConnCase, async: true

  test "GET /openapi.json serves the OpenAPI spec", %{conn: conn} do
    conn = get(conn, "/openapi.json")
    assert conn.status == 200

    spec = json_response(conn, 200)
    assert spec["openapi"] =~ "3."
    assert spec["info"]["title"] == "Acta API"
    assert spec["info"]["version"] == "0.1.0"
    assert spec["paths"]["/healthz"]
  end
end
