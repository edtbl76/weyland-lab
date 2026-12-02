# C6: configuration read and VALIDATED once, at startup, so a bad value stops the service before it serves. B268.
const DEFAULT_GREETING = "hello, weyland"
const EMPTY_GREETING = "GOLDEN_GREETING must not be empty"

struct Settings
    greeting::String
end

struct ConfigError <: Exception
    msg::String
end
Base.showerror(io::IO, e::ConfigError) = print(io, e.msg)

function settings_from_env(env)
    greeting = get(env, "GOLDEN_GREETING", DEFAULT_GREETING)
    isempty(strip(greeting)) && throw(ConfigError(EMPTY_GREETING))
    return Settings(greeting)
end
