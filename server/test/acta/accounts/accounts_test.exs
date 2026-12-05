defmodule Acta.AccountsTest do
  use Acta.DataCase, async: true

  alias Acta.Accounts

  describe "register_user/1" do
    test "registers a user with a valid email and password" do
      {:ok, user} =
        Accounts.register_user(%{
          email: "Scorer@Example.org",
          password: "correct horse battery staple",
          display_name: "Scorer"
        })

      assert user.email == "scorer@example.org"
      assert user.display_name == "Scorer"
      assert is_binary(user.hashed_password)
      refute user.id |> is_nil()
    end

    test "rejects a duplicate email" do
      {:ok, _} = Accounts.register_user(%{email: "a@example.org", password: "12345678", display_name: "A"})

      {:error, changeset} =
        Accounts.register_user(%{email: "A@example.org", password: "12345678", display_name: "B"})

      assert %{email: ["has already been taken"]} = errors_on(changeset)
    end

    test "rejects an invalid email and a short password" do
      {:error, changeset} =
        Accounts.register_user(%{email: "not-an-email", password: "short", display_name: "X"})

      errors = errors_on(changeset)
      assert "must have the @" in errors.email
      assert "should be at least 8 character(s)" in errors.password
    end
  end

  describe "authenticate_by_email_and_password/2" do
    setup do
      {:ok, user} =
        Accounts.register_user(%{email: "auth@example.org", password: "12345678", display_name: "A"})

      %{user: user}
    end

    test "returns the user for the right password", %{user: user} do
      assert {:ok, returned} = Accounts.authenticate_by_email_and_password("Auth@Example.org", "12345678")
      assert returned.id == user.id
    end

    test "refuses a wrong password like an unknown email" do
      assert {:error, :unauthorized} = Accounts.authenticate_by_email_and_password("auth@example.org", "wrong pass")
      assert {:error, :unauthorized} = Accounts.authenticate_by_email_and_password("nobody@example.org", "12345678")
    end

    test "refuses a disabled user", %{user: user} do
      Repo.update!(Ecto.Changeset.change(user, disabled_at: DateTime.utc_now()))
      assert {:error, :unauthorized} = Accounts.authenticate_by_email_and_password("auth@example.org", "12345678")
    end
  end

  describe "session tokens" do
    setup do
      {:ok, user} =
        Accounts.register_user(%{email: "sess@example.org", password: "12345678", display_name: "S"})

      %{user: user}
    end

    test "a generated token resolves to the user", %{user: user} do
      {token, _} = Accounts.generate_user_session_token(user)
      assert is_binary(token)
      assert %Acta.Accounts.User{id: id} = Accounts.user_by_session_token(token)
      assert id == user.id
    end

    test "an unknown token resolves to nil" do
      refute Accounts.user_by_session_token(:crypto.strong_rand_bytes(32))
    end

    test "deleting a token logs the session out", %{user: user} do
      {token, _} = Accounts.generate_user_session_token(user)
      :ok = Accounts.delete_session_token(token)
      refute Accounts.user_by_session_token(token)
    end
  end
end
