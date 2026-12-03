# Golden path — R / plumber (B268): the service on $PORT (default 8080). Started by run.sh (the image's CMD), which
# turns SIGTERM into the stop file main() watches.
source("plumber.R", chdir = TRUE)
main()
