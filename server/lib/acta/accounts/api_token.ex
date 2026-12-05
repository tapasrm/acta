defmodule Acta.Accounts.APIToken do
  @moduledoc false

  use Acta.Schema
  import Ecto.Changeset

  @derive {Jason.Encoder, only: [:id, :name, :kind, :expires_at, :revoked_at, :created_at]}
  schema "api_tokens" do
    field :name, :string
    field :kind, :string
    field :token_hash, :binary, redact: true
    field :expires_at, :utc_datetime_usec
    field :revoked_at, :utc_datetime_usec
    field :last_used_at, :utc_datetime_usec

    belongs_to :organization, Acta.Accounts.Organization
    # Device tokens act for a user; embed and service tokens do not.
    belongs_to :user, Acta.Accounts.User
    belongs_to :created_by_user, Acta.Accounts.User, foreign_key: :created_by, define?: true

    timestamps()
  end

  def changeset(token, attrs) do
    token
    |> cast(attrs, [:organization_id, :kind, :name, :user_id, :expires_at])
    |> validate_required([:organization_id, :kind, :name])
    |> validate_inclusion(:kind, ["device", "embed", "service"])
    |> unique_constraint(:token_hash, name: :api_tokens_token_hash_key)
  end
end
