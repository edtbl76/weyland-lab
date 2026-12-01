%% C11 (B267): OpenTelemetry over OTLP/HTTP, only when OTEL_EXPORTER_OTLP_ENDPOINT is set. The SDK reads its
%% configuration as it starts, so the release only LOADS it and setup/1 configures it from the env, then starts it;
%% without an endpoint it never starts and the API is a no-op. The server span is started and named by the middlewares
%% (no instrumentation package: the route template names it). The SDK exports what is left as it stops, after this app.
-module(golden_tracing).
-export([setup/2, start_server_span/1, end_server_span/4]).

setup(Service, Env) ->
    case maps:get("OTEL_EXPORTER_OTLP_ENDPOINT", Env, "") of
        "" -> ok;
        Endpoint ->
            Name = unicode:characters_to_binary(maps:get("OTEL_SERVICE_NAME", Env, binary_to_list(Service))),
            application:set_env(opentelemetry, span_processor, batch),
            application:set_env(opentelemetry, traces_exporter, otlp),
            application:set_env(opentelemetry, resource, [{service, #{name => Name}}]),
            application:set_env(opentelemetry_exporter, otlp_protocol, http_protobuf),
            application:set_env(opentelemetry_exporter, otlp_endpoint, Endpoint),
            {ok, _} = application:ensure_all_started(opentelemetry),
            ok
    end.

start_server_span(Req) ->
    otel_propagator_text_map:extract(maps:to_list(cowboy_req:headers(Req))),
    Tracer = opentelemetry:get_tracer(golden_cowboy),
    otel_tracer:start_span(Tracer, cowboy_req:method(Req), #{kind => server}).

end_server_span(Span, Method, Route, Status) ->
    otel_span:update_name(Span, <<Method/binary, " ", Route/binary>>),
    otel_span:set_attributes(Span, #{<<"http.request.method">> => Method, <<"http.route">> => Route,
                                     <<"http.response.status_code">> => Status}),
    Status >= 500 andalso otel_span:set_status(Span, opentelemetry:status(error, <<>>)),
    otel_span:end_span(Span).
