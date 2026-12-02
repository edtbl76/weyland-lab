# C7: the store the env asks for. A configured backend without the integration package (LibPQ: a weak dependency,
# installed only by the integration environment, never the image) is a startup failure, never a silent fallback to
# memory. B268.
const WITHOUT_BACKENDS = "GOLDEN_DATABASE_URL is set but the integration packages are not installed"
const LIBPQ = Base.PkgId(Base.UUID("194296ae-ab2e-5f79-8cd4-7183a0a5a0d1"), "LibPQ")

# The Postgres store's constructor: GoldenPgStoreExt adds its method when LibPQ is loaded.
function pg_store end

# What the backend needs and this install lacks.
missing_backends() = Base.find_package("LibPQ") === nothing ? ["LibPQ"] : String[]

function store_from_env(env)
    url = get(env, "GOLDEN_DATABASE_URL", "")
    isempty(url) && return MemoryStore()
    missing = missing_backends()
    isempty(missing) ||
        throw(ConfigError(WITHOUT_BACKENDS * " (missing: " * join(missing, ", ") * ")"))
    Base.require(LIBPQ)   # loading LibPQ loads the extension, which adds pg_store's method
    return Base.invokelatest(pg_store, url)
end
