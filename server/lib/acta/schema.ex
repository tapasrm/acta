defmodule Acta.Schema do
  @moduledoc """
  Shared schema conventions for the reference database (docs/db/schema.sql):
  uuid primary keys (`binary_id`), uuid foreign keys, and
  `created_at`/`updated_at` timestamps with microseconds.
  """

  defmacro __using__(_opts) do
    quote do
      @primary_key {:id, :binary_id, autogenerate: true}
      @foreign_key_type :binary_id
      @timestamps_opts [type: :utc_datetime_usec, inserted_at: :created_at]
      use Ecto.Schema
    end
  end
end
