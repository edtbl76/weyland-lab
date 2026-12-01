#!/usr/bin/env perl

# Deep contract v2, integration tier (B268): the Postgres store against a REAL Postgres, and this path's own API on it.
# Outside t/, so `prove -l` (the unit lane) never collects it; `prove -l integration/` (the integration-perl CI step,
# with the cpanfile's integration feature) runs it. A missing GOLDEN_DATABASE_URL FAILS: never "passed".
use Mojo::Base -strict, -signatures;
use Test::More;
use Test::Mojo;
use POSIX ();
use Golden::PgStore;
use Golden::Runtime;
use Golden::Settings;

my $database = $ENV{GOLDEN_DATABASE_URL}
    // BAIL_OUT("integration tier: GOLDEN_DATABASE_URL is missing; refusing to run (an unchecked backend is never 'passed')");

subtest 'the migration takes the same advisory lock as every other ecosystem' => sub {
    require Math::BigInt;
    is "$Golden::PgStore::MIGRATION_LOCK", Math::BigInt->from_hex('676F6C64656E')->bstr, 'the key is 0x676F6C64656E';
};

subtest 'Postgres stores items across a reopen' => sub {
    my $store = Golden::PgStore->new(url => $database);
    $store->open;
    my $made = $store->create('pg-item', ['x']);
    is_deeply $store->get($made->{id}), $made;
    $store->close;
    my $again = Golden::PgStore->new(url => $database);
    $again->open;
    is_deeply $again->get($made->{id}), $made, 'the item survives a new connection';
    $again->close;
};

# Replicas open the store at the same moment: proven on a database of its own (the race starts from no table), with
# eight PROCESSES. CREATE TABLE IF NOT EXISTS alone fails one opener (23505 / 42P07); the advisory lock serialises them.
subtest 'concurrent opens migrate the table once' => sub {
    my $admin = Mojo::Pg->new($database)->db;
    $admin->query('SET client_min_messages TO warning');
    # a constant name (an identifier cannot be a bind parameter); a leftover from a killed run is dropped first
    $admin->query('DROP DATABASE IF EXISTS golden_race_perl WITH (FORCE)');
    $admin->query('CREATE DATABASE golden_race_perl');
    (my $race = $database) =~ s{/[^/]*\z}{/golden_race_perl};
    my @pids;
    for (1 .. 8) {
        my $pid = fork // die "fork: $!";
        if ($pid == 0) {
            my $ok = eval { my $s = Golden::PgStore->new(url => $race); $s->open; $s->close; 1 };
            print STDERR "concurrent open failed: $@" unless $ok;
            POSIX::_exit($ok ? 0 : 1);
        }
        push @pids, $pid;
    }
    my @failed = grep { waitpid($_, 0); $? != 0 } @pids;
    is scalar @failed, 0, 'every concurrent open succeeded';
    $admin->query('DROP DATABASE IF EXISTS golden_race_perl WITH (FORCE)');
};

# This path's own API on Postgres: an item created through the API is read back through a NEW runtime on a NEW
# connection, so the API is on the database, not on memory.
subtest 'the API on Postgres' => sub {
    my $runtime = sub { Golden::Runtime->new(settings => Golden::Settings->from_env({}),
        store => Golden::PgStore->new(url => $database), log => sub {})->open };
    my $first = $runtime->();
    my $t = Test::Mojo->new('GoldenPerlMojolicious');
    $t->app->runtime($first);
    $t->post_ok('/items' => json => {name => 'api-postgres', tags => ['it']})->status_is(201);
    my $made = $t->tx->res->json;
    $first->close;
    my $second = $runtime->();
    $t->app->runtime($second);
    $t->get_ok("/items/$made->{id}")->status_is(200)->json_is($made);
    $second->close;
};

done_testing();
