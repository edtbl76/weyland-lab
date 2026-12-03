{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE ScopedTypeVariables #-}

-- | Golden path — Haskell / Scotty (B164; deep contract v2, B268). Runnable, ephemeral, extendable. The minimal
-- contract (docs/design/golden-paths.md): GET \/health \/ready \/metrics \/hello. Deep contract v2
-- (docs/concepts/golden-path-capabilities.md), each row in Scotty's idiom:
--
--   C1 routing      Scotty: GET \/items?limit&offset, GET \/items\/:id, POST \/items
--   C2 validation   by hand over aeson ('itemBody' in "Golden.Core"); a bad body, query, id or JSON is a 422 naming
--                   the field
--   C3 errors       a route throws an 'ApiError'; Scotty's 'defaultHandler' answers it, and anything else as a 500
--                   whose detail goes to the log; the 'notFound' route answers the envelope too
--   C4 middleware   a WAI middleware around Scotty's app: X-Request-ID (on the request too, so the error handler
--                   sees it) + one JSON access-log line
--   C5 metrics      http_requests_total{route,status} + http_request_duration_seconds by the route's template (Scotty
--                   does not expose the matched route, so the template comes from the same table the routes follow)
--   C6 config       'settingsFromEnv' at startup: a bad value prints the reason and exits 1
--   C7 DI           the 'Runtime' the routes are built with: its store, settings and metrics
--   C8 lifecycle    the store opens before serving; SIGTERM: not ready, Warp's graceful shutdown (stop accepting,
--                   wait for open connections), then the store closes
--   C9 tests        hspec in-process (Network.Wai.Test over 'goldenApplication'), and the built executable for real
--   C10 OpenAPI     skipped: Scotty produces no native document
--   C11 tracing     hs-opentelemetry over OTLP/HTTP when OTEL_EXPORTER_OTLP_ENDPOINT is set
--
-- Postgres (the integration tier) is integration/, a package of its own (this one + postgresql-simple) that registers
-- its store: Haskell has no optional dependencies, so the image's build carries no Postgres client at all.
-- Scaffold FROM it: scripts\/new-service.sh haskell\/scotty \<your-service\>.
module Lib
  ( goldenApplication
  , goldenApplicationWith
  , routeTemplate
  , serve
  ) where

import           Control.Concurrent         (threadDelay)
import           Control.Exception          (SomeException, displayException, fromException)
import           Control.Monad              (forM, forM_, unless, void)
import           Control.Monad.Catch        (Handler (..))
import           Control.Monad.IO.Class     (liftIO)
import           Data.Aeson                 (Value, encode, object, (.=))
import qualified Data.ByteString.Lazy       as LB
import           Data.Maybe                 (fromMaybe, isJust)
import           Data.Text                  (Text)
import qualified Data.Text                  as T
import qualified Data.Text.Encoding         as TE
import qualified Data.Text.IO               as TIO
import qualified Data.Text.Lazy             as TL
import           GHC.Clock                  (getMonotonicTime)
import           Network.HTTP.Types         (Method, Status, mkStatus, statusCode)
import           Network.Wai                (Application, Middleware, mapResponseHeaders, pathInfo, rawPathInfo,
                                             requestHeaders, requestMethod, responseStatus)
import           Network.Wai.Handler.Warp   (defaultSettings, runSettings, setBeforeMainLoop,
                                             setGracefulShutdownTimeout, setHost, setInstallShutdownHandler, setPort)
import qualified OpenTelemetry.Context      as Ctx
import           OpenTelemetry.Trace        (initializeGlobalTracerProvider)
import           OpenTelemetry.Trace.Core   (SpanArguments (..), SpanKind (Server), SpanStatus (Error), Tracer,
                                             TracerProvider, addAttribute, createSpan, defaultSpanArguments, endSpan,
                                             makeTracer, setStatus, shutdownTracerProvider, tracerOptions, updateName)
import           System.Directory           (doesFileExist)
import           System.Environment         (getEnvironment, lookupEnv, setEnv)
import           System.Exit                (ExitCode (ExitFailure), exitWith)
import           System.IO                  (hFlush, stderr, stdout)
import           System.Posix.Signals       (Handler (Catch), installHandler, sigTERM)
import           Web.Scotty                 (ActionM, ScottyM, body, defaultHandler, get, header, pathParam, post,
                                             queryParamMaybe, raw, scottyApp, setHeader, status, throw)
import qualified Web.Scotty                 as Scotty

import           Golden.Core

-- ── C1: the routes ─────────────────────────────────────────────────────────────────────────────────────────────

-- | The route table: method, path segments (Nothing = a capture), template. The routes below follow it, and C5
-- labels requests from it, since Scotty does not expose which route matched.
routeTable :: [(Method, [Maybe Text], Text)]
routeTable =
  [ ("GET", [Just "health"], "/health"), ("GET", [Just "ready"], "/ready"), ("GET", [Just "hello"], "/hello")
  , ("GET", [Just "metrics"], "/metrics"), ("GET", [Just "items"], "/items"), ("POST", [Just "items"], "/items")
  , ("GET", [Just "items", Nothing], "/items/{id}"), ("GET", [Just "boom"], "/boom"), ("GET", [Just "slow"], "/slow") ]

-- | The template a request matches ("unmatched" when none).
routeTemplate :: Method -> [Text] -> Text
routeTemplate method segments =
  case [t | (m, pat, t) <- routeTable, m == method, matches pat segments] of
    (t : _) -> t
    []      -> "unmatched"
  where matches pat segs = length pat == length segs && and (zipWith (\p s -> maybe True (== s) p) pat segs)

jsonOut :: Int -> Value -> ActionM ()
jsonOut code v = status (toStatus code) >> setHeader "Content-Type" "application/json" >> raw (encode v)

toStatus :: Int -> Status
toStatus code = mkStatus code ""

itemJson :: Item -> Value
itemJson i = object ["id" .= itemId i, "name" .= itemName i, "tags" .= itemTags i]

orThrow :: Either ApiError a -> ActionM a
orThrow = either throw pure

lazyText :: Maybe TL.Text -> Maybe Text
lazyText = fmap TL.toStrict

routes :: Runtime -> ScottyM ()
routes rt = do
  defaultHandler (Handler (answerError rt))
  get "/health" $ jsonOut 200 (object ["status" .= ("ok" :: Text)])
  get "/ready" $ do
    ready <- liftIO (isReady rt)
    unless ready (throw notReady)
    jsonOut 200 (object ["status" .= ("ready" :: Text)])
  get "/hello" $ do
    liftIO (hitHello (rtMetrics rt))
    jsonOut 200 (object ["service" .= serviceName, "message" .= greeting (rtSettings rt)])
  get "/metrics" $ do
    text <- liftIO (renderMetrics (rtMetrics rt))
    setHeader "Content-Type" "text/plain; version=0.0.4; charset=utf-8"
    raw (LB.fromStrict (TE.encodeUtf8 text))
  get "/items" $ do
    limit <- orThrow . (\v -> intParam "limit" v 20 1 100) . lazyText =<< queryParamMaybe "limit"
    offset <- orThrow . (\v -> intParam "offset" v 0 0 2147483647) . lazyText =<< queryParamMaybe "offset"
    items <- liftIO (storeList (rtStore rt) limit offset)
    jsonOut 200 (object ["items" .= map itemJson items, "limit" .= limit, "offset" .= offset])
  post "/items" $ do
    (name, tags) <- orThrow . itemBody =<< body
    item <- liftIO (storeCreate (rtStore rt) name tags)
    jsonOut 201 (itemJson item)
  get "/items/:id" $ do
    n <- orThrow . itemIdParam . TL.toStrict =<< pathParam "id"
    found <- liftIO (storeGet (rtStore rt) n)
    maybe (throw (notFound ("item " <> T.pack (show n) <> " not found"))) (jsonOut 200 . itemJson) found
  -- the tests' routes (GOLDEN_TEST_ROUTES=1): an unhandled error and an in-flight request
  get "/boom" $ do
    unless (rtTestRoutes rt) (throw (notFound "no route for GET /boom"))
    liftIO (ioError (userError "secret detail"))
  get "/slow" $ do
    unless (rtTestRoutes rt) (throw (notFound "no route for GET /slow"))
    gate <- liftIO (fromMaybe "/tmp" <$> lookupEnv "GOLDEN_SLOW_GATE")
    liftIO $ writeFile (gate ++ "/entered") ""
    let wait = do
          released <- doesFileExist (gate ++ "/release")
          unless released (threadDelay 50000 >> wait)
    liftIO wait
    jsonOut 200 (object ["done" .= True])
  Scotty.notFound $ do
    -- Scotty runs this for any unmatched request; the path comes from the request itself
    path <- maybe "" TL.toStrict <$> header "X-Golden-Path"
    method <- maybe "" TL.toStrict <$> header "X-Golden-Method"
    throw (notFound ("no route for " <> method <> " " <> path))

-- | C3: an ApiError answers its envelope; anything else is a 500 whose detail goes to the log.
answerError :: Runtime -> SomeException -> ActionM ()
answerError rt e = do
  rid <- maybe "" TL.toStrict <$> header "X-Request-ID"
  api <- case fromException e of
    Just (a :: ApiError) -> pure a
    Nothing -> do
      liftIO $ rtLog rt (TE.decodeUtf8 (LB.toStrict (encode (object
        ["event" .= ("unhandled_error" :: Text), "request_id" .= rid, "error" .= T.pack (displayException e)]))))
      pure internal
  status (toStatus (apiStatus api))
  setHeader "Content-Type" "application/json"
  raw (envelope api rid)

-- ── C3 + C4 + C5 + C11: the middleware ─────────────────────────────────────────────────────────────────────────

golden :: Maybe Tracer -> Runtime -> Middleware
golden mtracer rt app req respond = do
  started <- getMonotonicTime
  rid <- case lookup "X-Request-ID" (requestHeaders req) of
    Just r | r /= "" -> pure (TE.decodeUtf8 r)
    _ -> newRequestId
  let method = requestMethod req
      path = TE.decodeUtf8 (rawPathInfo req)
      own = [("X-Request-ID", TE.encodeUtf8 rid), ("X-Golden-Path", rawPathInfo req), ("X-Golden-Method", method)]
      req' = req { requestHeaders = own ++ filter ((`notElem` map fst own) . fst) (requestHeaders req) }
  mspan <- forM mtracer $ \t -> createSpan t Ctx.empty (TE.decodeUtf8 method) defaultSpanArguments { kind = Server }
  app req' $ \res -> do
    let res' = mapResponseHeaders (("X-Request-ID", TE.encodeUtf8 rid) :) res
        code = statusCode (responseStatus res)
        route = routeTemplate method (pathInfo req)
    received <- respond res'
    took <- subtract started <$> getMonotonicTime
    observe (rtMetrics rt) route code took
    rtLog rt (accessLine (TE.decodeUtf8 method) path code rid took)
    forM_ mspan $ \sp -> do
      updateName sp (TE.decodeUtf8 method <> " " <> route)
      addAttribute sp "http.request.method" (TE.decodeUtf8 method)
      addAttribute sp "http.route" route
      addAttribute sp "http.response.status_code" code
      unless (code < 500) (setStatus sp (Error ""))
      endSpan sp Nothing
    pure received

-- | The WAI application the server runs (and the tests call): the golden middleware around Scotty's app.
goldenApplicationWith :: Maybe Tracer -> Runtime -> IO Application
goldenApplicationWith mtracer rt = golden mtracer rt <$> scottyApp (routes rt)

goldenApplication :: Runtime -> IO Application
goldenApplication = goldenApplicationWith Nothing

-- ── the process: C6, C8, C11 ───────────────────────────────────────────────────────────────────────────────────

stdoutLine :: Text -> IO ()
stdoutLine l = TIO.putStrLn l >> hFlush stdout

refuse :: Text -> IO a
refuse reason = do
  TIO.hPutStrLn stderr (TE.decodeUtf8 (LB.toStrict (encode (object
    ["event" .= ("startup_refused" :: Text), "error" .= reason]))))
  hFlush stderr
  exitWith (ExitFailure 1)

-- | C11: a tracer provider when OTEL_EXPORTER_OTLP_ENDPOINT is set (the SDK reads the OTEL_* environment).
startTracing :: [(String, String)] -> IO (Maybe TracerProvider)
startTracing env
  | maybe True null (lookup "OTEL_EXPORTER_OTLP_ENDPOINT" env) = pure Nothing
  | otherwise = do
      unless (isJust (lookup "OTEL_SERVICE_NAME" env)) (setEnv "OTEL_SERVICE_NAME" (T.unpack serviceName))
      Just <$> initializeGlobalTracerProvider

serve :: IO ()
serve = do
  env <- getEnvironment
  settings <- either refuse pure (settingsFromEnv env)
  store <- either refuse pure =<< storeFromEnv env
  rt <- newRuntime settings store stdoutLine (lookup "GOLDEN_TEST_ROUTES" env == Just "1")
  provider <- startTracing env
  app <- goldenApplicationWith ((\p -> makeTracer p "golden-haskell-scotty" tracerOptions) <$> provider) rt
  runtimeOpen rt
  let port = maybe 8080 read (lookup "PORT" env)
      -- SIGTERM: not ready, then close the listening socket; Warp's graceful shutdown then waits for the open
      -- connections (up to 30 s) before runSettings returns
      onTerm closeSocket = void (installHandler sigTERM (Catch (runtimeDraining rt >> closeSocket)) Nothing)
      warp = setPort port . setHost "*" . setGracefulShutdownTimeout (Just 30) . setInstallShutdownHandler onTerm
           . setBeforeMainLoop (stdoutLine "{\"event\":\"started\",\"service\":\"golden-haskell-scotty\"}")
           $ defaultSettings
  runSettings warp app
  runtimeClose rt
  stdoutLine "{\"event\":\"store_closed\"}"
  forM_ provider (\p -> void (shutdownTracerProvider p Nothing))
