import Config

if config_env() == :test do
  config :tidewave,
    debug: true
end
