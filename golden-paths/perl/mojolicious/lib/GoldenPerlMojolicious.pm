package GoldenPerlMojolicious;

# Golden path — Perl / Mojolicious (B164; deep contract v2, B268). Runnable, ephemeral, extendable. The minimal
# contract (docs/design/golden-paths.md): GET /health /ready /metrics /hello. Deep contract v2
# (docs/concepts/golden-path-capabilities.md), each row in Mojolicious's idiom:
#
#   C1 routing      GET /items?limit&offset, GET /items/:id, POST /items
#   C2 validation   Mojolicious::Validator (name: a string of 1-64 characters) + the tags rule; a bad body, query, id
#                   or JSON is a 422 naming the field
#   C3 errors       a route dies with a Golden::ApiError and answer() renders the envelope; anything else reaches
#                   Mojolicious's exception rendering, which this app turns into a 500 envelope (detail to the log)
#   C4 middleware   the around_dispatch hook: X-Request-ID + one JSON access-log line per request
#   C5 metrics      http_requests_total{route,status} + http_request_duration_seconds, by the matched route pattern
#   C6 config       Golden::Settings at startup: an empty GOLDEN_GREETING stops the service (exit non-zero)
#   C7 DI           the app's runtime attribute: its store, settings and metrics
#   C8 lifecycle    script/golden_perl_mojolicious: the store opens before the daemon listens; SIGTERM stops
#                   accepting, finishes in-flight requests (Mojo::IOLoop->stop_gracefully), then closes the store
#   C9 tests        Test::Mojo in-process (t/contract.t), and the script for real (t/process.t)
#   C10 OpenAPI     skipped: Mojolicious produces no native document
#   C11 tracing     OpenTelemetry over OTLP/HTTP when the endpoint is set (Golden::Tracing)
#
# Scaffold FROM it: scripts/new-service.sh perl/mojolicious <your-service>.
use Mojo::Base 'Mojolicious', -signatures;
use Mojo::JSON qw(decode_json);
use Time::HiRes qw(time);
use Golden::ApiError;
use Golden::Http;
use Golden::Runtime;
use Golden::Tracing;

# The one place a scaffolded service is renamed (scripts/new-service.sh rewrites this token).
our $SERVICE_NAME = 'golden-perl-mojolicious';

has 'runtime';

sub startup ($self) {
    $self->secrets(['golden-path-no-sessions']);
    $self->validator->add_check(string => sub ($v, $name, $value, @) {
        # a JSON string, never a number (1 is not a name)
        no warnings 'experimental::builtin';
        return !builtin::created_as_string($value);
    });

    # C4 + C5 + C11: around every dispatch, including the error renderings.
    $self->hook(around_dispatch => sub ($next, $c) {
        my $started = time;
        my $rid     = Golden::Http::request_id($c->req->headers->header('X-Request-ID'));
        $c->stash(request_id => $rid);
        $c->res->headers->header('X-Request-ID' => $rid);
        my $span = Golden::Tracing::start_server_span($c);
        $next->();
        my $finish = sub {
            my $route  = Golden::Http::template($c->stash('golden.route'));
            my $status = $c->res->code // 500;
            my $took   = time - $started;
            my $rt     = $c->app->runtime;
            $rt->metrics->observe($route, $status, $took);
            $rt->write(Golden::Http::access_line($c->req->method, $c->req->url->path->to_string, $status, $rid, $took));
            Golden::Tracing::end_server_span($span, $c->req->method, $route, $status);
        };
        # a delayed response (render_later) finishes on the transaction's finish event
        $c->tx->res->code ? $finish->() : $c->tx->on(finish => $finish);
    });

    # The matched route's pattern, for the metrics and the span (a dispatch with no route leaves it unset).
    $self->hook(around_action => sub ($next, $c, $action, $last) {
        $c->stash('golden.route' => $c->match->endpoint->pattern->unparsed) if $c->match->endpoint;
        return $next->();
    });

    # C3: Mojolicious's own error renderings leave as the envelope.
    $self->hook(before_render => sub ($c, $args) {
        my $template = $args->{template} // '';
        if ($template eq 'not_found') {
            $self->_envelope($c, $args,
                Golden::ApiError->not_found('no route for ' . $c->req->method . ' ' . $c->req->url->path));
        }
        elsif ($template eq 'exception') {
            my $error = $args->{exception} // $c->stash('exception');
            $c->app->runtime->write(Golden::Http::error_line($c->stash('request_id') // '', $error));
            $self->_envelope($c, $args, Golden::ApiError->internal);
        }
    });

    my $r = $self->routes;

    $r->get('/health' => sub ($c) { $c->render(json => {status => 'ok'}) });

    $r->get('/ready' => sub ($c) {
        answer($c, sub {
            die Golden::ApiError->not_ready unless $c->app->runtime->ready;
            $c->render(json => {status => 'ready'});
        });
    });

    $r->get('/hello' => sub ($c) {
        my $rt = $c->app->runtime;
        $rt->metrics->hit_hello;
        $c->render(json => {service => $SERVICE_NAME, message => $rt->settings->greeting});
    });

    $r->get('/metrics' => sub ($c) {
        $c->res->headers->content_type('text/plain; version=0.0.4; charset=utf-8');
        $c->render(text => $c->app->runtime->metrics->render);
    });

    $r->get('/items' => sub ($c) {
        answer($c, sub {
            my $limit  = Golden::Http::int_param('limit',  $c->param('limit'),  20, 1, 100);
            my $offset = Golden::Http::int_param('offset', $c->param('offset'), 0,  0, 2**31 - 1);
            my $items  = $c->app->runtime->store->list($limit, $offset);
            $c->render(json => {items => $items, limit => $limit, offset => $offset});
        });
    });

    $r->get('/items/:id' => sub ($c) {
        answer($c, sub {
            my $id   = Golden::Http::item_id($c->param('id'));
            my $item = $c->app->runtime->store->get($id) // die Golden::ApiError->not_found("item $id not found");
            $c->render(json => $item);
        });
    });

    $r->post('/items' => sub ($c) {
        answer($c, sub {
            my $body = item_body($c);
            $c->render(status => 201, json => $c->app->runtime->store->create($body->{name}, $body->{tags}));
        });
    });

    # The tests' routes (GOLDEN_TEST_ROUTES=1): an unhandled error and an in-flight request.
    if ($ENV{GOLDEN_TEST_ROUTES}) {
        $r->get('/boom' => sub ($c) { die "secret detail\n" });
        $r->get('/slow' => sub ($c) {
            my $gate = $ENV{GOLDEN_SLOW_GATE};
            open my $f, '>', "$gate/entered" or die $!;
            close $f;
            $c->render_later;
            my $id;
            $id = Mojo::IOLoop->recurring(0.05 => sub {
                return unless -e "$gate/release";
                Mojo::IOLoop->remove($id);
                $c->render(json => {done => \1});
            });
        });
    }
}

# Runs a route's body; a Golden::ApiError it dies with (C2's 422, C3's 404/503) is answered as the envelope; any other
# error goes on to Mojolicious's exception rendering (a 500 envelope).
sub answer ($c, $body) {
    eval { $body->(); 1 } and return;
    my $error = $@;
    die $error unless ref $error && $error->isa('Golden::ApiError');
    $c->render(status => $error->status, json => $error->envelope($c->stash('request_id') // ''));
}

# C2: the body's rules (name: a string of 1-64 characters; tags: at most 5, each a string). Every failing field named.
sub item_body ($c) {
    my $body = eval { decode_json($c->req->body) };
    die Golden::ApiError->invalid({field => 'body', message => 'malformed JSON'}) if $@;
    die Golden::ApiError->invalid({field => 'body', message => 'must be a JSON object'}) unless ref $body eq 'HASH';

    my $v = $c->validation->input($body);
    $v->required('name')->string->size(1, 64);
    my @fields = map { {field => $_, message => 'must be a string of 1-64 characters'} } @{$v->failed};

    my $tags = $body->{tags} // [];
    no warnings 'experimental::builtin';
    if (ref $tags ne 'ARRAY' || @$tags > 5 || grep { ref || builtin::created_as_number($_) } @$tags) {
        push @fields, {field => 'tags', message => 'must be a list of at most 5 strings'};
    }
    die Golden::ApiError->invalid(@fields) if @fields;
    return {name => $body->{name}, tags => $tags};
}

sub _envelope ($self, $c, $args, $error) {
    $args->{json} = $error->envelope($c->stash('request_id') // '');
    $args->{status} = $error->status;
    delete $args->{template};
}

1;
