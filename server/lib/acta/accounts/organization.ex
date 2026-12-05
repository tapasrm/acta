defmodule Acta.Accounts.Organization do
  @moduledoc false

  use Acta.Schema
  import Ecto.Changeset

  @derive {Jason.Encoder, only: [:id, :slug, :name]}
  schema "organizations" do
    field :slug, :string
    field :name, :string

    timestamps()
  end

  def changeset(org, attrs) do
    org
    |> cast(attrs, [:slug, :name])
    |> validate_required([:slug, :name])
    |> update_change(:slug, &String.downcase/1)
    |> validate_format(:slug, ~r/^[a-z0-9][a-z0-9-]{1,62}$/,
      message: "must start with a letter or digit and contain only lowercase letters, digits and dashes"
    )
    |> unique_constraint(:slug, name: :organizations_slug_key)
  end
end
