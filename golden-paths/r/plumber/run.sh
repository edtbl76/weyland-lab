#!/bin/sh
# The image's CMD (B268): runs the R service and turns SIGTERM (or SIGINT) into a stop file it checks between requests.
# R's own runtime cannot drain on a signal (SIGTERM ends it; SIGINT interrupts the request in flight); see R/server.R.
# Exits with R's own status: 0 after a graceful stop, 1 when startup refused the configuration.
stop_file=$(mktemp -u "${TMPDIR:-/tmp}/golden-stop.XXXXXX")
GOLDEN_STOP_FILE=$stop_file Rscript entrypoint.R &
pid=$!
trap 'touch "$stop_file"' TERM INT
while :; do
  wait "$pid"
  rc=$?
  # a trapped signal interrupts wait (status > 128) while R is still running: wait again for R's own status
  kill -0 "$pid" 2>/dev/null || break
done
rm -f "$stop_file"
exit "$rc"
