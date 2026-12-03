{-# LANGUAGE OverloadedStrings #-}

-- | Deep contract v2, integration tier (B268): the Postgres store against a REAL Postgres, and this path's own
-- application on it. Printing TAP that scripts/ci/tap2junit.pl turns into JUnit (the integration-haskell CI step).
-- A missing GOLDEN_DATABASE_URL FAILS: never "passed".
module Main (main) where

import           Control.Concurrent           (forkIO)
import           Control.Concurrent.MVar
import           Control.Exception            (SomeException, displayException, try)
import           Control.Monad                (forM, replicateM, unless, void, when)
import           Data.Aeson                   (Value (..), decode)
import qualified Data.Aeson.KeyMap            as KM
import qualified Data.ByteString.Char8        as BC
import           Data.IORef
import           Data.Maybe                   (catMaybes, fromMaybe)
import qualified Data.Text                    as T
import           Database.PostgreSQL.Simple   (close, connectPostgreSQL, execute_)
import           Network.HTTP.Types           (methodGet, methodPost, statusCode)
import           Network.Wai.Test             (SRequest (..), SResponse (..), defaultRequest, runSession, setPath,
                                               srequest)
import           Network.Wai                  (requestMethod)
import           System.Environment           (lookupEnv)
import           System.Exit                  (exitWith, ExitCode (..))
import           System.IO                    (hFlush, stdout)

import           Golden.Core
import           Lib                          (goldenApplication)
import           PgStore                      (migrationLock, pgStore)

main :: IO ()
main = do
  counts <- newIORef (0 :: Int, 0 :: Int)
  let ok :: Bool -> String -> String -> IO ()
      ok cond name detail = do
        n <- atomicModifyIORef' counts (\(k, f) -> ((k + 1, if cond then f else f + 1), k + 1))
        putStrLn ((if cond then "ok " else "not ok ") ++ show n ++ " - " ++ name)
        unless (cond || null detail) $ putStrLn ("# " ++ concatMap (\ch -> if ch == '\n' then "\n# " else [ch]) detail)
        hFlush stdout
  database <- fromMaybe "" <$> lookupEnv "GOLDEN_DATABASE_URL"
  when (null database) $ do
    putStrLn "Bail out! integration tier: GOLDEN_DATABASE_URL is missing; refusing to run (an unchecked backend is never 'passed')"
    exitWith (ExitFailure 1)
  registerPostgresStore pgStore
  let env = [("GOLDEN_DATABASE_URL", database)]
      storeOf e = storeFromEnv e >>= either (fail . T.unpack) pure

  ok (migrationLock == 0x676F6C64656E && show migrationLock == "113728257549678")
     "the migration takes the same advisory lock as every other ecosystem" ""

  r2 <- try $ do
    store <- storeOf env
    storeOpen store
    made <- storeCreate store "pg-item" ["x"]
    again <- storeOf env
    storeOpen again
    got <- storeGet again (itemId made)
    storeClose store >> storeClose again
    pure (made, got)
  case r2 of
    Left e -> ok False "Postgres stores items across a reopen" (displayException (e :: SomeException))
    Right (made, got) -> ok (got == Just made) "Postgres stores items across a reopen" (show got)

  -- Replicas open the store at the same moment: proven on a database of its own (the race starts from no table),
  -- eight opens at once, each on its own connection. CREATE TABLE IF NOT EXISTS alone fails one opener (23505 /
  -- 42P07); the advisory lock serialises them.
  r3 <- try $ do
    admin <- connectPostgreSQL (BC.pack database)
    void (execute_ admin "SET client_min_messages TO warning")
    -- a constant name (an identifier cannot be a bind parameter); a leftover from a killed run is dropped first
    void (execute_ admin "DROP DATABASE IF EXISTS golden_race_haskell WITH (FORCE)")
    void (execute_ admin "CREATE DATABASE golden_race_haskell")
    let race = reverse (dropWhile (/= '/') (reverse database)) ++ "golden_race_haskell"
    results <- replicateM 8 $ do
      done <- newEmptyMVar
      _ <- forkIO $ do
        r <- try $ do
          s <- storeOf [("GOLDEN_DATABASE_URL", race)]
          storeOpen s >> storeClose s
        putMVar done (either (\e -> Just (displayException (e :: SomeException))) (const Nothing) r)
      pure done
    errors <- forM results takeMVar
    void (execute_ admin "DROP DATABASE IF EXISTS golden_race_haskell WITH (FORCE)")
    close admin
    pure (catMaybes errors)
  case r3 of
    Left e -> ok False "concurrent opens migrate the table once" (displayException (e :: SomeException))
    Right errs -> ok (null errs) "concurrent opens migrate the table once" (unlines errs)

  -- This path's own application on Postgres: an item created through it is read back through a NEW runtime on a
  -- NEW store, so the handler is on the database, not on memory.
  r4 <- try $ do
    let installed = do
          store <- storeOf env
          settings <- either (fail . T.unpack) pure (settingsFromEnv [])
          rt <- newRuntime settings store (const (pure ())) False
          runtimeOpen rt
          app <- goldenApplication rt
          pure (rt, app)
        call app method path body = runSession (srequest (SRequest (setPath defaultRequest { requestMethod = method } path) body)) app
    (rt1, app1) <- installed
    made <- call app1 methodPost "/items" "{\"name\":\"api-postgres\",\"tags\":[\"it\"]}"
    runtimeClose rt1
    let idOf = case decode (simpleBody made) of
          Just (Object o) | Just (Number n) <- KM.lookup "id" o -> show (round n :: Int)
          _ -> "0"
    (rt2, app2) <- installed
    got <- call app2 methodGet (BC.pack ("/items/" ++ idOf)) ""
    runtimeClose rt2
    pure (made, got)
  case r4 of
    Left e -> ok False "the handler on Postgres" (displayException (e :: SomeException))
    Right (made, got) -> do
      let item = decode (simpleBody got) :: Maybe Value
          fieldIs k v = case item of
            Just (Object o) -> KM.lookup k o == Just v
            _ -> False
      ok (statusCode (simpleStatus made) == 201 && statusCode (simpleStatus got) == 200
          && simpleBody got == simpleBody made && fieldIs "name" (String "api-postgres")
          && fieldIs "tags" (Array (pure (String "it"))))
         "the handler on Postgres" (show (simpleBody made) ++ " / " ++ show (simpleBody got))

  (n, failed) <- readIORef counts
  putStrLn ("1.." ++ show n)
  hFlush stdout
  exitWith (if failed == 0 then ExitSuccess else ExitFailure 1)
