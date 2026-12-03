-- | Golden path — Haskell / Scotty (B268): the service on $PORT (default 8080); SIGTERM drains and stops.
module Main (main) where

import Lib (serve)

main :: IO ()
main = serve
