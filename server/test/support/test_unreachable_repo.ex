defmodule Acta.TestUnreachableRepo do
  @moduledoc """
  A real repo pointed at a closed port, so failure paths can be exercised
  against genuine connection errors instead of mocks.
  """

  use Ecto.Repo, otp_app: :acta, adapter: Ecto.Adapters.Postgres
end
