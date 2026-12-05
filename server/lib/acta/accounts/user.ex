defmodule Acta.Accounts.User do
  @moduledoc false

  use Acta.Schema
  import Ecto.Changeset

  @derive {Jason.Encoder, only: [:id, :email, :display_name]}
  schema "users" do
    field :email, :string
    field :display_name, :string
    field :hashed_password, :string, redact: true
    field :email_confirmed_at, :utc_datetime_usec
    field :disabled_at, :utc_datetime_usec

    # Password is virtual; only the bcrypt hash is persisted.
    field :password, :string, virtual: true, redact: true

    has_many :memberships, Acta.Accounts.OrganizationMembership

    timestamps()
  end

  def registration_changeset(user, attrs) do
    user
    |> cast(attrs, [:email, :display_name, :password])
    |> validate_required([:email, :display_name, :password])
    |> update_change(:email, &String.trim/1)
    |> update_change(:email, &String.downcase/1)
    |> validate_format(:email, ~r/^[^@,;\s]+@[^@,;\s]+$/, message: "must have the @")
    |> validate_length(:password, min: 8, max: 128)
    |> unique_constraint(:email, name: :users_email_key)
    |> put_password_hash()
  end

  defp put_password_hash(%Ecto.Changeset{valid?: true, changes: %{password: password}} = changeset) do
    put_change(changeset, :hashed_password, Bcrypt.hash_pwd_salt(password))
  end

  defp put_password_hash(changeset), do: changeset
end
