#!/usr/bin/env perl

# Deep contract v2 (B268): the minimal contract and C1-C8, one subtest per row, through the REAL Mojolicious app
# in-process (Test::Mojo). Each subtest installs a fresh runtime (store, settings, metrics, log capture). The rows and
# expected values are every other ecosystem's (docs/concepts/golden-path-capabilities.md); the service run for real
# is t/process.t.
use Mojo::Base -strict, -signatures;
use Test::More;
use Test::Mojo;
use Mojo::JSON qw(decode_json encode_json);
use Golden::Runtime;
use Golden::Settings;
use Golden::Store;
use Golden::Stores;

$ENV{GOLDEN_TEST_ROUTES} = 1;

# A store whose every call fails (C3 + C7: a backend failure is the service's 500, never a crash).
package BrokenStore {
    sub new ($class) { bless {}, $class }
    sub open  {1}
    sub close {1}
    sub create { die "store detail: connection reset\n" }
    sub get    { die "store detail: connection reset\n" }
    sub list   { die "store detail: connection reset\n" }
}

my @lines;
sub fresh (%opts) {
    @lines = ();
    my $runtime = Golden::Runtime->new(
        settings => Golden::Settings->from_env($opts{env} // {}),
        store    => $opts{store} // Golden::Store->new,
        log      => sub ($line) { push @lines, $line },
    );
    $runtime->open;
    my $t = Test::Mojo->new('GoldenPerlMojolicious');
    $t->app->runtime($runtime);
    $t->app->log->level('fatal');
    return ($t, $runtime);
}

sub code_of ($t)   { eval { $t->tx->res->json->{error}{code} } }
sub names ($t, $field) {
    my $fields = eval { $t->tx->res->json->{error}{fields} } // [];
    return scalar grep { $_->{field} eq $field } @$fields;
}

subtest 'the minimal contract: /health, /hello and /metrics' => sub {
    my ($t) = fresh();
    $t->get_ok('/health')->status_is(200)->json_is({status => 'ok'});
    $t->get_ok('/hello')->status_is(200)
        ->json_is({service => $GoldenPerlMojolicious::SERVICE_NAME, message => 'hello, weyland'});
    is $GoldenPerlMojolicious::SERVICE_NAME, 'golden-perl-mojolicious';
    $t->get_ok('/metrics')->status_is(200)->content_like(qr/^golden_hello_requests_total 1$/m);
};

subtest 'C1: create, get and list' => sub {
    my ($t) = fresh();
    $t->post_ok('/items' => json => {name => 'widget', tags => ['a']})->status_is(201)
        ->json_is({id => 1, name => 'widget', tags => ['a']});
    $t->get_ok('/items/1')->status_is(200)->json_is({id => 1, name => 'widget', tags => ['a']});
    $t->get_ok('/items')->status_is(200)
        ->json_is({items => [{id => 1, name => 'widget', tags => ['a']}], limit => 20, offset => 0});
};

subtest 'C1: limit and offset page the list' => sub {
    my ($t) = fresh();
    $t->post_ok('/items' => json => {name => $_}) for qw(a b c);
    $t->get_ok('/items?limit=1&offset=1')->status_is(200)
        ->json_is({items => [{id => 2, name => 'b', tags => []}], limit => 1, offset => 1});
};

subtest 'C2: an invalid body is a 422 naming the field' => sub {
    my ($t) = fresh();
    for my $case (['{"name":""}', 'name'], [encode_json({name => 'x' x 65}), 'name'], ['{"tags":[]}', 'name'],
        ['{"name":"ok","tags":["1","2","3","4","5","6"]}', 'tags'], ['{"name":"ok","tags":[1]}', 'tags'],
        ['{"name":"ok","tags":"not-a-list"}', 'tags'], ['{"name":1}', 'name'])
    {
        my ($body, $field) = @$case;
        $t->post_ok('/items' => {'Content-Type' => 'application/json'} => $body);
        ok $t->tx->res->code == 422 && (code_of($t) // '') eq 'validation_failed' && names($t, $field),
            "$body -> 422 naming $field" or diag $t->tx->res->body;
    }
};

subtest 'C2: an invalid query or id is a 422 naming it' => sub {
    my ($t) = fresh();
    for my $case (['/items?limit=0', 'limit'], ['/items?limit=101', 'limit'], ['/items?offset=-1', 'offset'],
        ['/items?limit=x', 'limit'], ['/items/abc', 'id'])
    {
        my ($path, $field) = @$case;
        $t->get_ok($path);
        ok $t->tx->res->code == 422 && names($t, $field), "$path -> 422 naming $field" or diag $t->tx->res->body;
    }
};

subtest 'C2: malformed JSON is a 422' => sub {
    my ($t) = fresh();
    $t->post_ok('/items' => {'Content-Type' => 'application/json'} => '{"name":')->status_is(422);
    is code_of($t), 'validation_failed';
};

subtest 'C3: an unknown id is a 404 envelope with the request id' => sub {
    my ($t) = fresh();
    $t->get_ok('/items/999' => {'X-Request-ID' => 'rid-404'})->status_is(404)
        ->json_is({error => {code => 'not_found', message => 'item 999 not found', request_id => 'rid-404'}});
};

subtest 'C3: an unknown route is a 404 envelope' => sub {
    my ($t) = fresh();
    $t->get_ok('/nope' => {'X-Request-ID' => 'rid-nope'})->status_is(404)
        ->json_is('/error/code' => 'not_found')->json_is('/error/request_id' => 'rid-nope');
};

subtest 'C3: a method the route does not take is an envelope' => sub {
    my ($t) = fresh();
    $t->delete_ok('/health' => {'X-Request-ID' => 'rid-method'});
    ok $t->tx->res->code == 404 || $t->tx->res->code == 405, 'a 404 or 405';
    $t->json_is('/error/request_id' => 'rid-method');
};

subtest 'C3: an unhandled error is a 500 that hides the detail' => sub {
    my ($t) = fresh();
    $t->get_ok('/boom' => {'X-Request-ID' => 'rid-boom'})->status_is(500)
        ->json_is('/error/code' => 'internal')->json_is('/error/request_id' => 'rid-boom')
        ->content_unlike(qr/secret detail/);
    like join("\n", @lines), qr/secret detail/, 'the detail is in the log';
    $t->get_ok('/health')->status_is(200, 'still serving');
};

subtest 'C3: a store failure is a 500 on every items route' => sub {
    my ($t) = fresh(store => BrokenStore->new);
    $t->post_ok('/items' => json => {name => 'x'})->status_is(500)->json_is('/error/code' => 'internal')
        ->content_unlike(qr/store detail/);
    $t->get_ok('/items/1')->status_is(500)->json_is('/error/code' => 'internal');
    $t->get_ok('/items')->status_is(500)->json_is('/error/code' => 'internal');
    is scalar(() = join("\n", @lines) =~ /store detail/g), 3, 'each failure logged once';
};

subtest 'C4: the request id is echoed or generated' => sub {
    my ($t) = fresh();
    $t->get_ok('/health' => {'X-Request-ID' => 'abc-123'})->header_is('X-Request-ID' => 'abc-123');
    $t->get_ok('/health')->header_like('X-Request-ID' => qr/\A[0-9a-f]{32}\z/);
};

subtest 'C4: one JSON access-log line per request' => sub {
    my ($t) = fresh();
    $t->get_ok('/items/42' => {'X-Request-ID' => 'log-rid'});
    my @mine = grep {/"path":"\/items\/42"/} @lines;
    is scalar @mine, 1, 'one line' or diag explain \@lines;
    like $mine[0],
        qr/\A\{"method":"GET","path":"\/items\/42","status":404,"request_id":"log-rid","duration_ms":[0-9.]+\}\z/;
};

subtest 'C5: per-route counter and histogram by template' => sub {
    my ($t) = fresh();
    $t->get_ok('/items/12345');
    $t->get_ok('/metrics')->content_like(qr/^http_requests_total\{route="\/items\/\{id\}",status="404"\} 1$/m)
        ->content_like(qr/^http_request_duration_seconds_bucket\{/m)->content_unlike(qr/route="\/items\/12345"/);
};

subtest 'C6: the greeting shapes /hello, and an empty one is refused' => sub {
    my ($t) = fresh(env => {GOLDEN_GREETING => 'hi there'});
    $t->get_ok('/hello')->content_like(qr/hi there/);
    eval { Golden::Settings->from_env({GOLDEN_GREETING => ' '}) };
    like $@, qr/\A\Q$Golden::Settings::EMPTY_GREETING\E/;
};

subtest 'C6: a backend without the integration packages is refused' => sub {
    ok scalar Golden::Stores::missing_backends(),
        'the unit lane runs WITHOUT the integration packages (they never reach the image)';
    eval { Golden::Stores::from_env({GOLDEN_DATABASE_URL => 'postgresql://x'}) };
    like $@, qr/\A\Q$Golden::Stores::WITHOUT_BACKENDS\E/;
};

subtest 'C7: the injected store serves the routes' => sub {
    my $store = Golden::Store->new;
    $store->create('pre-seeded', ['di']);
    my ($t) = fresh(store => $store);
    $t->get_ok('/items/1')->json_is('/name' => 'pre-seeded');
};

subtest 'C8: /ready is 503 once draining, and closing closes the store' => sub {
    my $store = Golden::Store->new;
    my ($t, $runtime) = fresh(store => $store);
    $t->get_ok('/ready')->status_is(200);
    $runtime->draining;
    $t->get_ok('/ready')->status_is(503)->json_is('/error/code' => 'not_ready');
    $runtime->close;
    ok $store->closed, 'the store is closed';
};

done_testing();
