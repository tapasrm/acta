defmodule Acta.Health do
  @moduledoc """
  Liveness/readiness checks. The health endpoint answers `SELECT 1` against
  the configured repo (default `Acta.Repo`); tests may point
  `config :acta, :health_repo` at an unreachable database.
  """

  alias Ecto.Adapters.SQL

  @spec db_ok?(module() | nil) :: boolean()
  def db_ok?(repo \\ nil) do
    repo = repo || Application.get_env(:acta, :health_repo, Acta.Repo)

    case SQL.query(repo, "SELECT 1") do
      {:ok, _result} -> true
      {:error, _reason} -> false
    end
  end
end
