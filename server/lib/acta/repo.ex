defmodule Acta.Repo do
  use Ecto.Repo,
    otp_app: :acta,
    adapter: Ecto.Adapters.Postgres
end
