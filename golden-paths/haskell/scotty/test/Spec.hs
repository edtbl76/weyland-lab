{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE ScopedTypeVariables #-}

-- | Deep contract v2 (B268) for the Haskell / Scotty golden path. Two halves:
--
--   "contract"  the minimal contract and C1-C8 in-process, through the WAI 'Application' the server runs
--               ('goldenApplication': the golden middleware around Scotty's app), each item on a fresh runtime
--               (store, settings, metrics, captured log), driven with Network.Wai.Test.
--   "for real"  the built executable (cabal puts it on PATH through build-tool-depends): start and stop (SIGTERM),
--               the startup refusals (C6), the drain (C8) and an exported span (C11).
--
-- C10 is a recorded skip for Scotty (no native OpenAPI document).
module Main (main) where

import           Control.Concurrent       (forkIO, killThread, threadDelay)
import           Control.Concurrent.MVar
import           Control.Exception        (SomeException, bracket, try)
import           Control.Monad            (forM_, unless, when)
import           Data.Aeson               (Value (..), decode, encode, object, (.=))
import qualified Data.Aeson.Key           as K
import qualified Data.Aeson.KeyMap        as KM
import qualified Data.ByteString          as BS
import qualified Data.ByteString.Char8    as BC
import qualified Data.ByteString.Lazy     as LB
import           Data.IORef
import           Data.List                (isInfixOf)
import           Data.Maybe               (fromMaybe)
import           Data.Text                (Text)
import qualified Data.Text                as T
import qualified Data.Vector              as V
import qualified Network.HTTP.Client      as HC
import           Network.HTTP.Types       (ResponseHeaders, methodDelete, methodGet, methodPost, status200, statusCode)
import qualified Network.Socket           as NS
import           Network.Wai              (Application, requestHeaders, requestMethod, responseLBS, pathInfo,
                                           strictRequestBody)
import qualified Network.Wai.Handler.Warp as Warp
import           Network.Wai.Test         (SResponse (..), defaultRequest, runSession, setPath, srequest,
                                           SRequest (..))
import           System.Directory         (createDirectoryIfMissing, doesFileExist, getTemporaryDirectory)
import           System.Environment       (getEnvironment)
import           System.Exit              (ExitCode (..))
import           System.IO                (hClose, openTempFile)
import           System.Posix.Signals     (signalProcess, sigTERM)
import           System.Process
import           Test.Hspec

import           Golden.Core
import           Lib                      (goldenApplication)

-- ── in-process ─────────────────────────────────────────────────────────────────────────────────────────────────

data App = App { appRt :: Runtime, appLog :: IORef [Text], appWai :: Application }

fresh :: [(String, String)] -> Maybe ItemStore -> IO App
fresh vars mstore = do
  logRef <- newIORef []
  store <- maybe memoryStore pure mstore
  settings <- either (fail . T.unpack) pure (settingsFromEnv vars)
  rt <- newRuntime settings store (\l -> atomicModifyIORef' logRef (\ls -> (ls ++ [l], ()))) True
  runtimeOpen rt
  app <- goldenApplication rt
  pure (App rt logRef app)

data Reply = Reply { status :: Int, raw :: LB.ByteString, headersOf :: ResponseHeaders }

call :: App -> BS.ByteString -> BS.ByteString -> LB.ByteString -> Maybe BS.ByteString -> IO Reply
call a method target body rid = do
  let req = setPath defaultRequest { requestMethod = method
                                   , requestHeaders = maybe [] (\r -> [("X-Request-ID", r)]) rid } target
  res <- runSession (srequest (SRequest req body)) (appWai a)
  pure (Reply (statusCode (simpleStatus res)) (simpleBody res) (simpleHeaders res))

-- | Whether the first bytes occur in the second.
infixL :: LB.ByteString -> LB.ByteString -> Bool
infixL needle hay = LB.toStrict needle `BS.isInfixOf` LB.toStrict hay

json :: Reply -> Maybe Value
json = decode . raw

field :: Text -> Value -> Maybe Value
field k (Object o) = KM.lookup (K.fromText k) o
field _ _          = Nothing

errorOf :: Reply -> Maybe Value
errorOf r = json r >>= field "error"

codeOf :: Reply -> Maybe Value
codeOf r = errorOf r >>= field "code"

names :: Text -> Reply -> Bool
names f r = case errorOf r >>= field "fields" of
  Just (Array xs) -> any (\x -> field "field" x == Just (String f)) (V.toList xs)
  _               -> False

logLines :: App -> IO [Text]
logLines = readIORef . appLog

brokenStore :: IO ItemStore
brokenStore = do
  base <- memoryStore
  let boom :: IO a
      boom = fail "store detail: connection reset"
  pure base { storeCreate = \_ _ -> boom, storeGet = const boom, storeList = \_ _ -> boom }

contract :: Spec
contract = describe "golden-haskell-scotty deep contract v2" $ do
  it "the minimal contract: /health, /hello and /metrics" $ do
    a <- fresh [] Nothing
    h <- call a methodGet "/health" "" Nothing
    (status h, json h) `shouldBe` (200, Just (object ["status" .= ("ok" :: Text)]))
    hello <- call a methodGet "/hello" "" Nothing
    json hello `shouldBe` Just (object ["service" .= ("golden-haskell-scotty" :: Text), "message" .= ("hello, weyland" :: Text)])
    serviceName `shouldBe` "golden-haskell-scotty"
    m <- call a methodGet "/metrics" "" Nothing
    raw m `shouldSatisfy` (("\ngolden_hello_requests_total 1\n" :: LB.ByteString) `infixL`)

  it "C1: create, get and list" $ do
    a <- fresh [] Nothing
    made <- call a methodPost "/items" "{\"name\":\"widget\",\"tags\":[\"a\"]}" Nothing
    status made `shouldBe` 201
    json made `shouldBe` Just (object ["id" .= (1 :: Int), "name" .= ("widget" :: Text), "tags" .= (["a"] :: [Text])])
    got <- call a methodGet "/items/1" "" Nothing
    json got `shouldBe` json made
    list <- call a methodGet "/items" "" Nothing
    json list `shouldBe` Just (object ["items" .= [json made], "limit" .= (20 :: Int), "offset" .= (0 :: Int)])

  it "C1: limit and offset page the list" $ do
    a <- fresh [] Nothing
    forM_ ["a", "b", "c"] $ \n -> call a methodPost "/items" (encode (object ["name" .= (n :: Text)])) Nothing
    page <- call a methodGet "/items?limit=1&offset=1" "" Nothing
    (json page >>= field "items") `shouldBe` Just (Array (V.fromList [object ["id" .= (2 :: Int), "name" .= ("b" :: Text), "tags" .= ([] :: [Text])]]))
    (json page >>= field "limit", json page >>= field "offset") `shouldBe` (Just (Number 1), Just (Number 1))
    raw page `shouldSatisfy` (("\"tags\":[]" :: LB.ByteString) `infixL`)

  it "C2: an invalid body is a 422 naming the field" $ do
    a <- fresh [] Nothing
    let cases = [ ("{\"name\":\"\"}", "name"), (encode (object ["name" .= T.replicate 65 "x"]), "name")
                , ("{\"tags\":[]}", "name"), ("{\"name\":\"ok\",\"tags\":[\"1\",\"2\",\"3\",\"4\",\"5\",\"6\"]}", "tags")
                , ("{\"name\":\"ok\",\"tags\":[1]}", "tags"), ("{\"name\":\"ok\",\"tags\":\"not-a-list\"}", "tags")
                , ("{\"name\":1}", "name"), ("[1]", "body") ]
    forM_ cases $ \(b, f) -> do
      r <- call a methodPost "/items" b Nothing
      (b, status r, codeOf r, names f r) `shouldBe` (b, 422, Just (String "validation_failed"), True)
    -- 64 characters (code points), not UTF-8 bytes: a multi-byte name at the limit is valid
    ok <- call a methodPost "/items" (encode (object ["name" .= T.replicate 64 "\233"])) Nothing
    status ok `shouldBe` 201

  it "C2: an invalid query or id is a 422 naming it" $ do
    a <- fresh [] Nothing
    forM_ [ ("/items?limit=0", "limit"), ("/items?limit=101", "limit"), ("/items?offset=-1", "offset")
          , ("/items?limit=x", "limit"), ("/items/abc", "id"), ("/items/0", "id") ] $ \(p, f) -> do
      r <- call a methodGet p "" Nothing
      (p, status r, names f r) `shouldBe` (p, 422, True)

  it "C2: malformed JSON is a 422" $ do
    a <- fresh [] Nothing
    r <- call a methodPost "/items" "{\"name\":" Nothing
    (status r, codeOf r) `shouldBe` (422, Just (String "validation_failed"))

  it "C3: an unknown id is a 404 envelope with the request id" $ do
    a <- fresh [] Nothing
    r <- call a methodGet "/items/999" "" (Just "rid-404")
    status r `shouldBe` 404
    json r `shouldBe` Just (object ["error" .= object [ "code" .= ("not_found" :: Text), "message" .= ("item 999 not found" :: Text)
                                                       , "request_id" .= ("rid-404" :: Text) ]])

  it "C3: an unknown route is a 404 envelope" $ do
    a <- fresh [] Nothing
    r <- call a methodGet "/nope" "" (Just "rid-nope")
    (status r, codeOf r, errorOf r >>= field "request_id") `shouldBe` (404, Just (String "not_found"), Just (String "rid-nope"))

  it "C3: a method the route does not take is an envelope" $ do
    a <- fresh [] Nothing
    r <- call a methodDelete "/health" "" (Just "rid-method")
    status r `shouldSatisfy` (`elem` [404, 405])
    (errorOf r >>= field "request_id") `shouldBe` Just (String "rid-method")

  it "C3: an unhandled error is a 500 that hides the detail" $ do
    a <- fresh [] Nothing
    r <- call a methodGet "/boom" "" (Just "rid-boom")
    (status r, codeOf r, errorOf r >>= field "request_id") `shouldBe` (500, Just (String "internal"), Just (String "rid-boom"))
    raw r `shouldNotSatisfy` (("secret detail" :: LB.ByteString) `infixL`)
    ls <- logLines a
    ls `shouldSatisfy` any ("secret detail" `T.isInfixOf`)
    h <- call a methodGet "/health" "" Nothing
    status h `shouldBe` 200

  it "C3: a store failure is a 500 on every items route" $ do
    store <- brokenStore
    a <- fresh [] (Just store)
    forM_ [(methodPost, "/items", "{\"name\":\"x\"}"), (methodGet, "/items/1", ""), (methodGet, "/items", "")] $ \(m, p, b) -> do
      r <- call a m p b Nothing
      (p, status r, codeOf r, ("store detail" :: LB.ByteString) `infixL` raw r) `shouldBe` (p, 500, Just (String "internal"), False)
    ls <- logLines a
    length (filter ("store detail" `T.isInfixOf`) ls) `shouldBe` 3

  it "C4: the request id is echoed or generated" $ do
    a <- fresh [] Nothing
    e <- call a methodGet "/health" "" (Just "abc-123")
    lookup "X-Request-ID" (headersOf e) `shouldBe` Just "abc-123"
    g <- call a methodGet "/health" "" Nothing
    let rid = fromMaybe "" (lookup "X-Request-ID" (headersOf g))
    (BS.length rid, BC.all (`elem` ("0123456789abcdef" :: String)) rid) `shouldBe` (32, True)

  it "C4: one JSON access-log line per request" $ do
    a <- fresh [] Nothing
    _ <- call a methodGet "/items/42" "" (Just "log-rid")
    ls <- logLines a
    let mine = filter ("\"path\":\"/items/42\"" `T.isInfixOf`) ls
    map T.unpack mine `shouldSatisfy` ((== 1) . length)
    concatMap T.unpack mine `shouldStartWith` "{\"method\":\"GET\",\"path\":\"/items/42\",\"status\":404,\"request_id\":\"log-rid\",\"duration_ms\":"

  it "C5: per-route counter and histogram by template" $ do
    a <- fresh [] Nothing
    _ <- call a methodGet "/items/12345" "" Nothing
    m <- call a methodGet "/metrics" "" Nothing
    raw m `shouldSatisfy` (("\nhttp_requests_total{route=\"/items/{id}\",status=\"404\"} 1\n" :: LB.ByteString) `infixL`)
    raw m `shouldSatisfy` (("\nhttp_request_duration_seconds_bucket{" :: LB.ByteString) `infixL`)
    raw m `shouldNotSatisfy` (("route=\"/items/12345\"" :: LB.ByteString) `infixL`)

  it "C6: the greeting shapes /hello, and an empty one is refused" $ do
    a <- fresh [("GOLDEN_GREETING", "hi there")] Nothing
    r <- call a methodGet "/hello" "" Nothing
    (json r >>= field "message") `shouldBe` Just (String "hi there")
    settingsFromEnv [("GOLDEN_GREETING", " ")] `shouldSatisfy` either (emptyGreeting `T.isInfixOf`) (const False)

  it "C6: a backend this build lacks is refused" $ do
    missing <- missingBackends
    missing `shouldSatisfy` (not . null)   -- the image's build has no Postgres store: integration/ registers it
    r <- storeFromEnv [("GOLDEN_DATABASE_URL", "postgresql://x")]
    either (withoutBackends `T.isInfixOf`) (const False) r `shouldBe` True

  it "C7: the injected store serves the routes" $ do
    store <- memoryStore
    _ <- storeCreate store "pre-seeded" ["di"]
    a <- fresh [] (Just store)
    r <- call a methodGet "/items/1" "" Nothing
    (json r >>= field "name") `shouldBe` Just (String "pre-seeded")

  it "C8: /ready is 503 once draining, and closing closes the store" $ do
    store <- memoryStore
    a <- fresh [] (Just store)
    r1 <- call a methodGet "/ready" "" Nothing
    status r1 `shouldBe` 200
    runtimeDraining (appRt a)
    r2 <- call a methodGet "/ready" "" Nothing
    (status r2, codeOf r2) `shouldBe` (503, Just (String "not_ready"))
    runtimeClose (appRt a)
    closed <- storeIsClosed store
    closed `shouldBe` True

-- ── for real ───────────────────────────────────────────────────────────────────────────────────────────────────

freePort :: IO Int
freePort = do
  (port, sock) <- Warp.openFreePort
  NS.close sock
  pure port

data Server = Server { srvPort :: Int, srvHandle :: ProcessHandle, srvOut :: FilePath }

start :: [(String, String)] -> IO Server
start vars = do
  port <- freePort
  tmp <- getTemporaryDirectory
  (out, h) <- openTempFile tmp "golden-haskell.log"
  base <- getEnvironment
  let extra = ("PORT", show port) : vars
      environment = extra ++ filter (\(k, _) -> k `notElem` map fst extra) base
  (_, _, _, ph) <- createProcess (proc "golden-haskell-scotty" []) { env = Just environment, std_out = UseHandle h
                                                                    , std_err = UseHandle h }
  pure (Server port ph out)

output :: Server -> IO String
output s = do
  t <- BS.readFile (srvOut s)
  pure (BC.unpack t)

httpStatus :: HC.Manager -> Int -> String -> IO Int
httpStatus mgr port path = do
  r <- try $ do
    req <- HC.parseRequest ("http://127.0.0.1:" ++ show port ++ path)
    HC.httpNoBody req { HC.responseTimeout = HC.responseTimeoutMicro 2000000 } mgr
  pure $ either (\(_ :: SomeException) -> 0) (statusCode . HC.responseStatus) r

waitReady :: HC.Manager -> Server -> IO Bool
waitReady mgr s = go (480 :: Int)
  where go 0 = pure False
        go n = do
          ex <- getProcessExitCode (srvHandle s)
          case ex of
            Just _ -> pure False
            Nothing -> do
              st <- httpStatus mgr (srvPort s) "/ready"
              if st == 200 then pure True else threadDelay 250000 >> go (n - 1)

waitExit :: Server -> IO (Maybe ExitCode)
waitExit s = go (600 :: Int)
  where go 0 = pure Nothing
        go n = do
          ex <- getProcessExitCode (srvHandle s)
          maybe (threadDelay 100000 >> go (n - 1)) (pure . Just) ex

sigterm :: Server -> IO ()
sigterm s = do
  mpid <- getPid (srvHandle s)
  forM_ mpid (signalProcess sigTERM)

forReal :: Spec
forReal = describe "golden-haskell-scotty for real" $ do
  it "C8: serves until stopped (SIGTERM), then closes the store" $ do
    mgr <- HC.newManager HC.defaultManagerSettings
    s <- start []
    ready <- waitReady mgr s
    out0 <- output s
    (ready, "\"event\":\"started\"" `isInfixOf` out0) `shouldBe` (True, True)
    sigterm s
    ex <- waitExit s
    out <- output s
    (ex, "\"event\":\"store_closed\"" `isInfixOf` out) `shouldBe` (Just ExitSuccess, True)

  it "C6: startup refuses bad configuration and exits" $
    forM_ [ ("GOLDEN_GREETING", " ", "GOLDEN_GREETING must not be empty")
          , ("GOLDEN_DATABASE_URL", "postgresql://x", "GOLDEN_DATABASE_URL is set but this build has no") ] $ \(k, v, says) -> do
      s <- start [(k, v)]
      ex <- waitExit s
      out <- output s
      (k, ex, says `isInfixOf` out, "\"event\":\"started\"" `isInfixOf` out) `shouldBe` (k, Just (ExitFailure 1), True, False)

  it "C8: a graceful stop drains an in-flight request before the store closes" $ do
    mgr <- HC.newManager HC.defaultManagerSettings { HC.managerResponseTimeout = HC.responseTimeoutMicro 60000000 }
    tmp <- getTemporaryDirectory
    (gateFile, gh) <- openTempFile tmp "gate"
    hClose gh
    let gate = gateFile ++ ".d"
    createDirectoryIfMissing True gate
    s <- start [("GOLDEN_TEST_ROUTES", "1"), ("GOLDEN_SLOW_GATE", gate)]
    ready <- waitReady mgr s
    ready `shouldBe` True
    answer <- newEmptyMVar
    _ <- forkIO $ do
      req <- HC.parseRequest ("http://127.0.0.1:" ++ show (srvPort s) ++ "/slow")
      r <- try (HC.httpLbs req mgr)
      putMVar answer (either (\(e :: SomeException) -> (0, show e))
                             (\x -> (statusCode (HC.responseStatus x), BC.unpack (LB.toStrict (HC.responseBody x)))) r)
    let entered = gate ++ "/entered"
        waitEntered 0 = pure False
        waitEntered n = do
          e <- doesFileExist entered
          if e then pure True else threadDelay 50000 >> waitEntered (n - 1 :: Int)
    e <- waitEntered 400
    e `shouldBe` True
    sigterm s
    threadDelay 1000000
    early <- output s
    ("store_closed" `isInfixOf` early) `shouldBe` False   -- the store stays open while a request is in flight
    writeFile (gate ++ "/release") ""
    got <- takeMVar answer
    got `shouldBe` (200, "{\"done\":true}")
    ex <- waitExit s
    out <- output s
    (ex, "store_closed" `isInfixOf` out) `shouldBe` (Just ExitSuccess, True)

  it "C11: a request exports a server span over OTLP/HTTP" $ do
    bodies <- newIORef ([] :: [BS.ByteString])
    rport <- freePort
    let receiver req respond = do
          b <- strictRequestBody req
          when (pathInfo req == ["v1", "traces"]) $ atomicModifyIORef' bodies (\bs -> (bs ++ [LB.toStrict b], ()))
          respond (responseLBS status200 [] "")
    bracket (forkIO (Warp.run rport receiver)) killThread $ \_ -> do
      mgr <- HC.newManager HC.defaultManagerSettings
      s <- start [("OTEL_EXPORTER_OTLP_ENDPOINT", "http://127.0.0.1:" ++ show rport)]
      ready <- waitReady mgr s
      ready `shouldBe` True
      st <- httpStatus mgr (srvPort s) "/health"
      st `shouldBe` 200
      sigterm s
      ex <- waitExit s
      ex `shouldBe` Just ExitSuccess
      let poll 0 = BC.unpack . BS.concat <$> readIORef bodies
          poll n = do
            t <- BC.unpack . BS.concat <$> readIORef bodies
            if "GET /health" `isInfixOf` t then pure t else threadDelay 100000 >> poll (n - 1 :: Int)
      text <- poll 100
      out <- output s
      unless ("golden-haskell-scotty" `isInfixOf` text) $ expectationFailure ("no service name in the exported span; server said: " ++ out)
      ("GET /health" `isInfixOf` text) `shouldBe` True   -- the span is named by the route

main :: IO ()
main = hspec $ do
  contract
  forReal
