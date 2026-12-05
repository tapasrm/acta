defmodule ActaWeb.ApiSpec do
  @moduledoc """
  The OpenAPI 3 specification for the Acta API (plan-server §10). Controllers
  attach operation specs via `OpenApiSpex.ControllerSpecs`; this module is the
  single source rendered at `/openapi.json`, from which client SDKs generate.
  """

  alias OpenApiSpex.{Info, OpenApi, Operation, PathItem, Response, Schema}

  @spec spec() :: OpenApi.t()
  def spec do
    %OpenApi{
      info: %Info{
        title: "Acta API",
        version: "0.1.0",
        description:
          "Open sports scoring and publishing platform. Sport-agnostic core; " <>
            "rules come from pinned sport packs."
      },
      paths: %{
        "/healthz" => %PathItem{
          get: %Operation{
            tags: ["ops"],
            summary: "Health check",
            description: "Answers `SELECT 1` against the database; 503 when it is unreachable.",
            responses: %{
              "200" => %Response{
                description: "Service is healthy",
                content: %{
                  "application/json" => %{
                    "schema" => %Schema{
                      type: :object,
                      properties: %{"status" => %Schema{type: :string}}
                    }
                  }
                }
              },
              "503" => %Response{description: "Database unreachable"}
            }
          }
        }
      }
    }
  end
end
