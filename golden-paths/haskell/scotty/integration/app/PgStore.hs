{-# LANGUAGE OverloadedStrings #-}

-- | The ItemStore on Postgres (postgresql-simple), the long tail's integration tier: Postgres only, by design
-- (B268). Registered with the service by 'registerPostgresStore' (ItemsBackends.hs); the image's build never contains
-- it. One connection per store (postgresql-simple serialises its use across threads). Proven against a real
-- Postgres, never a mock.
module PgStore (migrationLock, pgStore) where

import           Control.Monad                    (void)
import           Data.Aeson                       (decodeStrict, encode)
import qualified Data.ByteString.Char8            as BC
import qualified Data.ByteString.Lazy             as LB
import           Data.IORef
import           Data.Maybe                       (fromMaybe)
import           Data.Text                        (Text)
import qualified Data.Text.Encoding               as TE
import           Database.PostgreSQL.Simple

import           Golden.Core                      (Item (..), ItemStore (..))

-- | The advisory-lock key the items migration holds; the same constant in every ecosystem ("golden").
migrationLock :: Integer
migrationLock = 0x676F6C64656E

itemsTable :: Query
itemsTable = "CREATE TABLE IF NOT EXISTS items (\
             \ id BIGSERIAL PRIMARY KEY,\
             \ name TEXT NOT NULL CHECK (char_length(name) BETWEEN 1 AND 64),\
             \ tags TEXT[] NOT NULL DEFAULT '{}')"

toItem :: (Int, Text, Text) -> Item
toItem (i, n, tags) = Item i n (fromMaybe [] (decodeStrict (TE.encodeUtf8 tags)))

pgStore :: String -> IO ItemStore
pgStore url = do
  conn <- newIORef Nothing
  closed <- newIORef False
  let use = readIORef conn >>= maybe (fail "the store is not open") pure
  pure ItemStore
    { -- Creates the items table under a transaction-scoped advisory lock: replicas that open at the same moment
      -- queue behind one another, because CREATE TABLE IF NOT EXISTS alone races (23505 / 42P07).
      storeOpen = do
        c <- connectPostgreSQL (BC.pack url)
        writeIORef conn (Just c)
        withTransaction c $ do
          void (execute_ c "SET LOCAL client_min_messages TO warning")
          _ <- query c "SELECT pg_advisory_xact_lock(?)::text" (Only migrationLock) :: IO [Only Text]
          void (execute_ c itemsTable)
        writeIORef closed False
    , storeClose = do
        readIORef conn >>= mapM_ close
        writeIORef conn Nothing
        writeIORef closed True
    , storeIsClosed = readIORef closed
      -- tags travel as a JSON array (a text[] literal would need its own escaping)
    , storeCreate = \name tags -> do
        c <- use
        rows <- query c "INSERT INTO items (name, tags) VALUES (?, ARRAY(SELECT json_array_elements_text(?::json))) \
                        \RETURNING id::int, name, array_to_json(tags)::text"
                  (name, TE.decodeUtf8 (LB.toStrict (encode tags)))
        case rows of
          (r : _) -> pure (toItem r)
          [] -> fail "INSERT returned no row"
    , storeGet = \i -> do
        c <- use
        rows <- query c "SELECT id::int, name, array_to_json(tags)::text FROM items WHERE id = ?" (Only i)
        pure (toItem <$> safeHead rows)
    , storeList = \limit offset -> do
        c <- use
        map toItem <$> query c "SELECT id::int, name, array_to_json(tags)::text FROM items ORDER BY id LIMIT ? OFFSET ?"
                         (limit, offset)
    }
  where safeHead (x : _) = Just x
        safeHead []      = Nothing
