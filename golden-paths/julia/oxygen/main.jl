# Container entrypoint: the Oxygen.jl golden-path server on $PORT (default 8080). Stop it with SIGUSR2 (the image's
# STOPSIGNAL) for a graceful drain. Run with: julia --project=. main.jl
using OxygenGolden

OxygenGolden.main()
