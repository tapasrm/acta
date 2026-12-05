defmodule Acta.Accounts do
  @moduledoc """
  Users, sessions and authorization (plan-server §6; ADR-107).

  Email/password users have a bcrypt hash; OAuth-only users have none
  (`hashed_password` is nullable in the reference schema). Sessions are
  random tokens; only their SHA-256 hash is stored.
  """

  import Ecto.Query, warn: false

  alias Acta.Repo
  alias Acta.Accounts.{APIToken, User}

  ## Registration

  @doc "Registers a user from an email/password/display_name map."
  @spec register_user(map()) :: {:ok, User.t()} | {:error, Ecto.Changeset.t()}
  def register_user(attrs) do
    %User{}
    |> User.registration_changeset(attrs)
    |> Repo.insert()
  end

  ## Authentication

  @doc """
  Authenticates by email and password. Returns the user, or
  {:error, :unauthorized} — the same answer for unknown user and bad
  password, to avoid account enumeration.
  """
  @spec authenticate_by_email_and_password(String.t(), String.t()) ::
          {:ok, User.t()} | {:error, :unauthorized}
  def authenticate_by_email_and_password(email, password)
      when is_binary(email) and is_binary(password) do
    query = from(u in User, where: u.email == ^String.downcase(String.trim(email)))

    with %User{hashed_password: hashed} = user when not is_nil(hashed) <- Repo.one(query),
         true <- Bcrypt.verify_pass(password, hashed),
         false <- disabled?(user) do
      {:ok, user}
    else
      _ -> {:error, :unauthorized}
    end
  end

  defp disabled?(%User{disabled_at: nil}), do: false
  defp disabled?(%User{}), do: true

  ## Sessions

  @doc "Generates a session token; only its SHA-256 hash is stored."
  @spec generate_user_session_token(User.t()) :: {binary(), User.t()}
  def generate_user_session_token(%User{} = user) do
    token = new_token()

    %Acta.Accounts.UserToken{user_id: user.id, token_hash: hash(token), context: "session"}
    |> Repo.insert!()

    {token, user}
  end

  @doc "Resolves a session token to its user, or nil."
  @spec user_by_session_token(binary()) :: User.t() | nil
  def user_by_session_token(token) when is_binary(token) do
    from(t in Acta.Accounts.UserToken,
      join: u in assoc(t, :user),
      where: t.context == "session" and t.token_hash == ^hash(token),
      select: u
    )
    |> Repo.one()
    |> reject_if_disabled()
  end

  @doc "Deletes a session token (logout)."
  @spec delete_session_token(binary()) :: :ok
  def delete_session_token(token) when is_binary(token) do
    from(t in Acta.Accounts.UserToken, where: t.context == "session" and t.token_hash == ^hash(token))
    |> Repo.delete_all()

    :ok
  end

  defp reject_if_disabled(nil), do: nil
  defp reject_if_disabled(%User{} = user), do: unless(disabled?(user), do: user)

  defp new_token(n \\ 32), do: :crypto.strong_rand_bytes(n)

  defp hash(token), do: :crypto.hash(:sha256, token)

  ## Organizations

  @doc """
  Creates an organization and makes the creator its owner
  (organization_members). Both rows are inserted in one transaction.
  """
  @spec create_organization(map(), User.t()) :: {:ok, Acta.Accounts.Organization.t()} | {:error, Ecto.Changeset.t()}
  def create_organization(attrs, %User{} = creator) do
    changeset = Acta.Accounts.Organization.changeset(%Acta.Accounts.Organization{}, attrs)

    Ecto.Multi.new()
    |> Ecto.Multi.insert(:organization, changeset)
    |> Ecto.Multi.insert(:membership, fn %{organization: org} ->
      Ecto.build_assoc(creator, :memberships, organization_id: org.id, role: "owner")
    end)
    |> Repo.transaction()
    |> case do
      {:ok, %{organization: org}} -> {:ok, org}
      {:error, _step, changeset, _} -> {:error, changeset}
    end
  end

  ## API tokens (device, embed, service)

  @doc """
  Creates an API token. The plaintext token is returned once
  (`:token`); only its SHA-256 hash is stored.
  """
  @spec create_api_token(User.t(), map()) ::
          {:ok, %{api_token: APIToken.t(), token: binary()}} | {:error, Ecto.Changeset.t()}
  def create_api_token(%User{} = creator, attrs) do
    token = new_token()

    %APIToken{}
    |> APIToken.changeset(Map.put(attrs, :token_hash, hash(token)))
    |> Ecto.Changeset.put_change(:created_by, creator.id)
    |> Repo.insert()
    |> case do
      {:ok, api_token} -> {:ok, %{api_token: api_token, token: token}}
      {:error, changeset} -> {:error, changeset}
    end
  end

  @doc "Revokes an API token."
  @spec revoke_api_token(APIToken.t()) :: {:ok, APIToken.t()} | {:error, Ecto.Changeset.t()}
  def revoke_api_token(%APIToken{} = token) do
    token
    |> Ecto.Changeset.change(revoked_at: DateTime.utc_now())
    |> Repo.update()
  end

  @doc "Resolves a plaintext API token to a valid (unrevoked, unexpired) row, or nil."
  @spec api_token(binary()) :: APIToken.t() | nil
  def api_token(token) when is_binary(token) do
    now = DateTime.utc_now()

    from(t in APIToken,
      where:
        t.token_hash == ^hash(token) and
          is_nil(t.revoked_at) and
          (is_nil(t.expires_at) or t.expires_at > ^now),
      preload: [:user],
      limit: 1
    )
    |> Repo.one()
  end
end
