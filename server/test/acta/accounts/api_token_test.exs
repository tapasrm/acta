defmodule Acta.Accounts.APITokenTest do
  use Acta.DataCase, async: true

  alias Acta.Accounts
  alias Acta.Repo

  setup do
    {:ok, user} = Accounts.register_user(%{email: "tok@example.org", password: "12345678", display_name: "T"})
    {:ok, org} = Accounts.create_organization(%{slug: "org-tok", name: "Token Org"}, user)
    %{user: user, org: org}
  end

  describe "create_api_token/2" do
    test "creates a device token: plaintext returned once, only the hash stored", %{user: user, org: org} do
      {:ok, %{api_token: token, token: plaintext}} =
        Accounts.create_api_token(user, %{
          organization_id: org.id,
          kind: :device,
          name: "Scorer phone",
          user_id: user.id
        })

      assert token.kind == "device"
      assert is_binary(plaintext) and plaintext != token.token_hash
      stored = Repo.reload!(token)
      assert stored.token_hash != plaintext
    end

    test "rejects a device token without a user (CHECK kind <> 'device' OR user_id IS NOT NULL)", %{user: user, org: org} do
      assert {:error, %Ecto.Changeset{}} =
               Accounts.create_api_token(user, %{organization_id: org.id, kind: :device, name: "X"})
    end

    test "creates an embed token without a user", %{user: user, org: org} do
      {:ok, %{api_token: token}} =
        Accounts.create_api_token(user, %{organization_id: org.id, kind: :embed, name: "Widget"})

      assert token.kind == "embed"
    end
  end

  describe "api_token/1" do
    test "resolves the token to itself (with user preloaded)", %{user: user, org: org} do
      {:ok, %{api_token: token, token: plaintext}} =
        Accounts.create_api_token(user, %{organization_id: org.id, kind: :device, name: "d", user_id: user.id})

      assert %{id: id} = Accounts.api_token(plaintext)
      assert id == token.id
    end

    test "unknown token resolves to nil" do
      refute Accounts.api_token("nope")
    end

    test "revoked tokens do not resolve", %{user: user, org: org} do
      {:ok, %{api_token: token, token: plaintext}} =
        Accounts.create_api_token(user, %{organization_id: org.id, kind: :device, name: "d", user_id: user.id})

      {:ok, _} = Accounts.revoke_api_token(token)
      refute Accounts.api_token(plaintext)
    end

    test "expired tokens do not resolve", %{user: user, org: org} do
      {:ok, %{token: plaintext}} =
        Accounts.create_api_token(user, %{
          organization_id: org.id,
          kind: :device,
          name: "d",
          user_id: user.id,
          expires_at: DateTime.add(DateTime.utc_now(), -3600)
        })

      refute Accounts.api_token(plaintext)
    end
  end
end
