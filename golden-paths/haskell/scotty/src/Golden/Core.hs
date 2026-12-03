{-# LANGUAGE OverloadedStrings #-}

-- | The framework-free half of the Haskell golden path (B268): settings (C6), the item store and the store the env
-- asks for (C7), the HTTP-side rules (C2, C3, C4), the metrics (C5) and the runtime (C7, C8). "Lib" wires them into
-- Scotty and Warp.
module Golden.Core
  ( -- * C6 settings
    Settings (..)
  , serviceName
  , defaultGreeting
  , emptyGreeting
  , settingsFromEnv
    -- * C7 stores
  , Item (..)
  , ItemStore (..)
  , memoryStore
  , withoutBackends
  , registerPostgresStore
  , missingBackends
  , storeFromEnv
    -- * the HTTP rules
  , ApiError (..)
  , FieldError
  , invalid
  , notFound
  , notReady
  , internal
  , envelope
  , newRequestId
  , accessLine
  , intParam
  , itemIdParam
  , itemBody
    -- * C5 metrics
  , Metrics
  , newMetrics
  , hitHello
  , observe
  , renderMetrics
    -- * the runtime
  , Runtime (..)
  , newRuntime
  , runtimeOpen
  , runtimeDraining
  , runtimeClose
  , isReady
  ) where

import           Control.Exception      (Exception)
import           Data.Aeson             (Value (..), eitherDecode, encode, object, (.=))
import           Data.Either            (lefts)
import qualified Data.Aeson.Key         as K
import qualified Data.Aeson.KeyMap      as KM
import qualified Data.ByteString        as BS
import qualified Data.ByteString.Lazy   as LB
import           Data.IORef
import qualified Data.Map.Strict        as M
import           Data.Text              (Text)
import qualified Data.Text              as T
import qualified Data.Text.Encoding     as TE
import qualified Data.Text.Read         as TR
import qualified Data.Vector            as V
import           System.IO              (IOMode (ReadMode), withBinaryFile)
import           System.IO.Unsafe       (unsafePerformIO)
import           Text.Printf            (printf)

-- ── C6 ─────────────────────────────────────────────────────────────────────────────────────────────────────────

-- | Stable service identity. The scaffolder rewrites this for a real service.
serviceName :: Text
serviceName = "golden-haskell-scotty"

defaultGreeting, emptyGreeting :: Text
defaultGreeting = "hello, weyland"
emptyGreeting = "GOLDEN_GREETING must not be empty"

newtype Settings = Settings { greeting :: Text } deriving (Show)

-- | Configuration read and VALIDATED once, at startup: a bad value is a Left with the reason.
settingsFromEnv :: [(String, String)] -> Either Text Settings
settingsFromEnv env =
  let g = maybe defaultGreeting T.pack (lookup "GOLDEN_GREETING" env)
   in if T.null (T.strip g) then Left emptyGreeting else Right (Settings g)

-- ── C7 ─────────────────────────────────────────────────────────────────────────────────────────────────────────

data Item = Item { itemId :: Int, itemName :: Text, itemTags :: [Text] } deriving (Eq, Show)

-- | A store is a record of operations, so the in-memory one, the Postgres one (integration/) and a test's broken one
-- are interchangeable.
data ItemStore = ItemStore
  { storeOpen     :: IO ()
  , storeClose    :: IO ()
  , storeIsClosed :: IO Bool
  , storeCreate   :: Text -> [Text] -> IO Item
  , storeGet      :: Int -> IO (Maybe Item)
  , storeList     :: Int -> Int -> IO [Item]
  }

-- | C7's default store: in memory, alive as long as the process.
memoryStore :: IO ItemStore
memoryStore = do
  items <- newIORef ([] :: [Item])
  closed <- newIORef False
  pure ItemStore
    { storeOpen = writeIORef closed False
    , storeClose = writeIORef closed True
    , storeIsClosed = readIORef closed
    , storeCreate = \name tags -> atomicModifyIORef' items $ \is ->
        let item = Item (length is + 1) name tags in (is ++ [item], item)
    , storeGet = \i -> do
        is <- readIORef items
        pure (if i >= 1 && i <= length is then Just (is !! (i - 1)) else Nothing)
    , storeList = \limit offset -> take limit . drop offset <$> readIORef items
    }

withoutBackends :: Text
withoutBackends = "GOLDEN_DATABASE_URL is set but this build has no Postgres store"

-- | Set by the integration package (integration/: this one + postgresql-simple); empty in the image's build. Haskell
-- has no optional dependencies, so the image's build carries no Postgres client at all.
postgresStore :: IORef (Maybe (String -> IO ItemStore))
postgresStore = unsafePerformIO (newIORef Nothing)
{-# NOINLINE postgresStore #-}

registerPostgresStore :: (String -> IO ItemStore) -> IO ()
registerPostgresStore = writeIORef postgresStore . Just

-- | What a configured backend needs and this build lacks.
missingBackends :: IO [Text]
missingBackends = maybe ["postgres"] (const []) <$> readIORef postgresStore

-- | The store the env asks for: memory, or Postgres when configured AND this build has it (never a silent fallback).
storeFromEnv :: [(String, String)] -> IO (Either Text ItemStore)
storeFromEnv env = case lookup "GOLDEN_DATABASE_URL" env of
  Nothing -> Right <$> memoryStore
  Just "" -> Right <$> memoryStore
  Just url -> do
    make <- readIORef postgresStore
    missing <- missingBackends
    case make of
      Nothing -> pure (Left (withoutBackends <> " (missing: " <> T.intercalate ", " missing <> ")"))
      Just mk -> Right <$> mk url

-- ── the HTTP rules ──────────────────────────────────────────────────────────────────────────────────────────────

type FieldError = (Text, Text)

-- | An API error: a handler throws one and the error handler (Lib) answers the envelope.
data ApiError = ApiError { apiStatus :: Int, apiCode :: Text, apiMessage :: Text, apiFields :: [FieldError] }
  deriving (Show)

instance Exception ApiError

invalid :: [FieldError] -> ApiError
invalid = ApiError 422 "validation_failed" "the request is invalid"

notFound :: Text -> ApiError
notFound m = ApiError 404 "not_found" m []

notReady, internal :: ApiError
notReady = ApiError 503 "not_ready" "the service is starting" []
internal = ApiError 500 "internal" "internal error" []

-- | C3's one error shape: {"error": {code, message, request_id[, fields]}}.
envelope :: ApiError -> Text -> LB.ByteString
envelope e rid =
  encode $ object
    [ "error" .= object
        ( ["code" .= apiCode e, "message" .= apiMessage e, "request_id" .= rid]
            ++ [ "fields" .= [object ["field" .= f, "message" .= m] | (f, m) <- apiFields e] | not (null (apiFields e)) ]
        )
    ]

-- | A new 32-hex request id, from the kernel's random source.
newRequestId :: IO Text
newRequestId = do
  bytes <- withBinaryFile "/dev/urandom" ReadMode (`BS.hGet` 16)
  pure (T.pack (concatMap (printf "%02x") (BS.unpack bytes)))

-- | C4's JSON access-log line, in the order every ecosystem writes it.
accessLine :: Text -> Text -> Int -> Text -> Double -> Text
accessLine method path status rid seconds =
  T.concat
    [ "{\"method\":", js method, ",\"path\":", js path, ",\"status\":", T.pack (show status)
    , ",\"request_id\":", js rid, ",\"duration_ms\":", T.pack (printf "%.3f" (seconds * 1000)), "}" ]
  where js = TE.decodeUtf8 . LB.toStrict . encode

-- | C2's rule for a query parameter: the default when absent, else an Int in [low, high] or a 422 naming it.
intParam :: Text -> Maybe Text -> Int -> Int -> Int -> Either ApiError Int
intParam _ Nothing def _ _ = Right def
intParam name (Just raw) _ low high = case TR.signed TR.decimal raw of
  Right (v, rest) | T.null rest, T.length raw <= 10 ->
    if v >= low && v <= high then Right v else Left (invalid [(name, T.pack (printf "must be between %d and %d" low high))])
  _ -> Left (invalid [(name, "must be an integer")])

-- | C2's rule for the path id: a positive integer or a 422 naming it.
itemIdParam :: Text -> Either ApiError Int
itemIdParam raw = case TR.decimal raw of
  Right (v, rest) | T.null rest, T.length raw <= 9, v >= 1 -> Right v
  _ -> Left (invalid [("id", "must be a positive integer")])

-- | C2: the body's rules (name: a string of 1-64 characters; tags: at most 5, each a string). Every failing field
-- named; Data.Text counts characters (code points).
itemBody :: LB.ByteString -> Either ApiError (Text, [Text])
itemBody raw = case eitherDecode raw of
  Left _ -> Left (invalid [("body", "malformed JSON")])
  Right (Object o) ->
    let name = case KM.lookup (K.fromText "name") o of
          Just (String n) | T.length n >= 1, T.length n <= 64 -> Right n
          _ -> Left ("name", "must be a string of 1-64 characters")
        tags = case KM.lookup (K.fromText "tags") o of
          Nothing -> Right []
          Just Null -> Right []
          Just (Array xs) | V.length xs <= 5, Just ts <- traverse asText (V.toList xs) -> Right ts
          _ -> Left ("tags", "must be a list of at most 5 strings")
     in case (name, tags) of
          (Right n, Right ts) -> Right (n, ts)
          _ -> Left (invalid (lefts [name] ++ lefts [tags]))
  Right _ -> Left (invalid [("body", "must be a JSON object")])
  where asText (String t) = Just t
        asText _ = Nothing

-- ── C5 ─────────────────────────────────────────────────────────────────────────────────────────────────────────

buckets :: [Double]
buckets = [0.005, 0.01, 0.025, 0.05, 0.1, 0.25, 0.5, 1, 2.5, 5, 10]

data Histogram = Histogram { hBuckets :: [Int], hSum :: Double, hCount :: Int }

data MetricsState = MetricsState
  { mHello    :: Int
  , mRequests :: M.Map (Text, Int) Int
  , mLatency  :: M.Map Text Histogram
  }

newtype Metrics = Metrics (IORef MetricsState)

newMetrics :: IO Metrics
newMetrics = Metrics <$> newIORef (MetricsState 0 M.empty M.empty)

hitHello :: Metrics -> IO ()
hitHello (Metrics ref) = atomicModifyIORef' ref (\m -> (m { mHello = mHello m + 1 }, ()))

-- | One request under its route template ("unmatched" when no route matched).
observe :: Metrics -> Text -> Int -> Double -> IO ()
observe (Metrics ref) route status seconds = atomicModifyIORef' ref $ \m ->
  let h0 = M.findWithDefault (Histogram (map (const 0) buckets) 0 0) route (mLatency m)
      h = Histogram (zipWith (\le n -> if seconds <= le then n + 1 else n) buckets (hBuckets h0)) (hSum h0 + seconds) (hCount h0 + 1)
   in (m { mRequests = M.insertWith (+) (route, status) 1 (mRequests m), mLatency = M.insert route h (mLatency m) }, ())

-- | C5 plus the minimal contract's hello counter, as Prometheus text exposition written by hand.
renderMetrics :: Metrics -> IO Text
renderMetrics (Metrics ref) = do
  m <- readIORef ref
  pure $ T.unlines $
    [ "# HELP golden_hello_requests_total Calls to the demo /hello endpoint"
    , "# TYPE golden_hello_requests_total counter"
    , "golden_hello_requests_total " <> tshow (mHello m)
    , "# HELP http_requests_total HTTP requests by route template and status"
    , "# TYPE http_requests_total counter" ]
    ++ [ "http_requests_total{route=\"" <> r <> "\",status=\"" <> tshow s <> "\"} " <> tshow n | ((r, s), n) <- M.toList (mRequests m) ]
    ++ [ "# HELP http_request_duration_seconds HTTP request latency by route template"
       , "# TYPE http_request_duration_seconds histogram" ]
    ++ concat
         [ [ "http_request_duration_seconds_bucket{route=\"" <> r <> "\",le=\"" <> tshow le <> "\"} " <> tshow n
           | (le, n) <- zip buckets (hBuckets h) ]
           ++ [ "http_request_duration_seconds_bucket{route=\"" <> r <> "\",le=\"+Inf\"} " <> tshow (hCount h)
              , "http_request_duration_seconds_sum{route=\"" <> r <> "\"} " <> tshow (hSum h)
              , "http_request_duration_seconds_count{route=\"" <> r <> "\"} " <> tshow (hCount h) ]
         | (r, h) <- M.toList (mLatency m) ]
  where tshow :: Show a => a -> Text
        tshow = T.pack . show

-- ── the runtime ────────────────────────────────────────────────────────────────────────────────────────────────

-- | C7: settings, the store, the metrics, readiness and the log; the server builds one from the env, the tests their own.
data Runtime = Runtime
  { rtSettings   :: Settings
  , rtStore      :: ItemStore
  , rtMetrics    :: Metrics
  , rtReady      :: IORef Bool
  , rtLog        :: Text -> IO ()
  , rtTestRoutes :: Bool
  }

newRuntime :: Settings -> ItemStore -> (Text -> IO ()) -> Bool -> IO Runtime
newRuntime settings store logLine testRoutes = do
  metrics <- newMetrics
  ready <- newIORef False
  pure (Runtime settings store metrics ready logLine testRoutes)

-- | C8: the store opens, then ready.
runtimeOpen :: Runtime -> IO ()
runtimeOpen rt = storeOpen (rtStore rt) >> writeIORef (rtReady rt) True

-- | C8: the stop has begun.
runtimeDraining :: Runtime -> IO ()
runtimeDraining rt = writeIORef (rtReady rt) False

runtimeClose :: Runtime -> IO ()
runtimeClose rt = runtimeDraining rt >> storeClose (rtStore rt)

isReady :: Runtime -> IO Bool
isReady = readIORef . rtReady
