defmodule Acta.Accounts.UserToken do
  @moduledoc false

  use Acta.Schema

  schema "user_tokens" do
    field :token_hash, :binary, redact: true
    field :context, :string
    field :sent_to, :string

    belongs_to :user, Acta.Accounts.User

    timestamps(updated_at: false)
  end
end
