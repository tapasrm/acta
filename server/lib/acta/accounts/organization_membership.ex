defmodule Acta.Accounts.OrganizationMembership do
  @moduledoc false

  use Acta.Schema

  @primary_key false
  schema "organization_members" do
    field :organization_id, :binary_id, primary_key: true
    field :user_id, :binary_id, primary_key: true
    field :role, :string

    timestamps(updated_at: false)
  end
end
