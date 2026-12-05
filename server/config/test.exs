import Config

# Configure your database
#
# The MIX_TEST_PARTITION environment variable can be used
# to provide built-in test partitioning in CI environment.
# Run `mix help test` for more information.
config :acta, Acta.Repo,
  username: System.get_env("PGUSER") || "tapasrm",
  password: System.get_env("PGPASSWORD"),
  hostname: System.get_env("PGHOST") || "localhost",
  port: String.to_integer(System.get_env("PGPORT") || "5432"),
  database: "acta_test#{System.get_env("MIX_TEST_PARTITION")}",
  pool: Ecto.Adapters.SQL.Sandbox,
  pool_size: System.schedulers_online() * 2

# Repo pointed at a closed port, for exercising database-down paths.
config :acta, Acta.TestUnreachableRepo,
  username: System.get_env("PGUSER") || "tapasrm",
  password: System.get_env("PGPASSWORD"),
  hostname: "127.0.0.1",
  port: 59999,
  database: "acta_unreachable",
  pool_size: 1

# We don't run a server during test. If one is required,
# you can enable the server option below.
config :acta, ActaWeb.Endpoint,
  http: [ip: {127, 0, 0, 1}, port: 4002],
  secret_key_base: "NxztzZ+nqYxpBD1ASa7rhT3VcVBXj09Dmpfs8+t7iSpIRXVl1wvzRcaycm7Jmxmy",
  server: false

# Print only warnings and errors during test
config :logger, level: :warning

# Initialize plugs at runtime for faster test compilation
config :phoenix, :plug_init_mode, :runtime

# Sort query params output of verified routes for robust url comparisons
config :phoenix,
  sort_verified_routes_query_params: true
