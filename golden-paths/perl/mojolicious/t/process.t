#!/usr/bin/env perl

# Deep contract v2 (B268): the service for REAL (script/golden_perl_mojolicious, the image's command) on a free port:
# start and SIGTERM, the startup refusals (C6), the drain (C8) and an exported span (C11).
use Mojo::Base -strict, -signatures;
use Test::More;
use IO::Socket::INET;
use File::Temp qw(tempdir);
use FindBin;
use POSIX qw(:sys_wait_h);
use Time::HiRes qw(sleep time);
use Mojo::UserAgent;

my $root = "$FindBin::Bin/..";

sub free_port () {
    my $s = IO::Socket::INET->new(Listen => 1, LocalAddr => '127.0.0.1', LocalPort => 0) or die $!;
    my $port = $s->sockport;
    close $s;
    return $port;
}

# Starts the service with %env; returns (port, pid, output file).
sub start (%env) {
    my $port = free_port();
    my $out  = tempdir(CLEANUP => 1) . '/out.log';
    my $pid  = fork // die "fork: $!";
    if ($pid == 0) {
        open STDOUT, '>', $out or die $!;
        open STDERR, '>&', \*STDOUT or die $!;
        $ENV{$_} = $env{$_} for keys %env;
        $ENV{PORT} = $port;
        chdir $root;
        exec $^X, '-Ilib', 'script/golden_perl_mojolicious' or die "exec: $!";
    }
    return ($port, $pid, $out);
}

sub slurp ($file) { open my $f, '<', $file or return ''; local $/; <$f> // '' }

sub get ($port, $path, $timeout = 30) {
    my $ua = Mojo::UserAgent->new(request_timeout => $timeout, connect_timeout => 2);
    my $tx = $ua->get("http://127.0.0.1:$port$path");
    return ($tx->res->code // 0, $tx->res->body);
}

sub wait_ready ($port, $pid) {
    for (1 .. 240) {
        return 0 if waitpid($pid, WNOHANG) == $pid;
        my ($code) = get($port, '/ready', 2);
        return 1 if $code == 200;
        sleep 0.25;
    }
    return 0;
}

sub exit_status ($pid, $seconds) {
    my $deadline = time + $seconds;
    while (time < $deadline) {
        return $? >> 8 if waitpid($pid, WNOHANG) == $pid;
        sleep 0.1;
    }
    kill 'KILL', $pid;
    waitpid $pid, 0;
    return 'did not exit';
}

subtest 'C8: the service serves until SIGTERM, then exits 0' => sub {
    my ($port, $pid, $out) = start();
    ok wait_ready($port, $pid), 'ready' or diag slurp($out);
    like slurp($out), qr/"event":"started"/;
    kill 'TERM', $pid;
    is exit_status($pid, 40), 0, 'exit 0' or diag slurp($out);
    like slurp($out), qr/"event":"store_closed"/;
};

subtest 'C6: startup refuses bad configuration and exits non-zero' => sub {
    for my $case (['GOLDEN_GREETING', ' ', qr/GOLDEN_GREETING must not be empty/],
        ['GOLDEN_DATABASE_URL', 'postgresql://x', qr/integration packages are not installed/])
    {
        my ($key, $value, $says) = @$case;
        my ($port, $pid, $out) = start($key => $value);
        my $status = exit_status($pid, 60);
        ok $status ne 'did not exit' && $status != 0, "$key: exit non-zero" or diag slurp($out);
        like slurp($out), $says, "$key: the reason is printed";
    }
};

subtest 'C8: SIGTERM drains an in-flight request before the store closes' => sub {
    my $gate = tempdir(CLEANUP => 1);
    my ($port, $pid, $out) = start(GOLDEN_TEST_ROUTES => 1, GOLDEN_SLOW_GATE => $gate);
    ok wait_ready($port, $pid), 'ready' or diag slurp($out);
    my $answer = tempdir(CLEANUP => 1) . '/answer';
    my $client = fork // die;
    if ($client == 0) {
        my ($code, $body) = get($port, '/slow', 60);
        open my $f, '>', $answer; print $f "$code $body"; close $f;
        POSIX::_exit(0);
    }
    for (1 .. 200) { last if -e "$gate/entered"; sleep 0.05 }
    ok -e "$gate/entered", 'the slow request reached its handler';
    kill 'TERM', $pid;
    sleep 0.5;
    unlike slurp($out), qr/store_closed/, 'the store is still open while a request is in flight';
    open my $f, '>', "$gate/release"; close $f;
    waitpid $client, 0;
    is slurp($answer), '200 {"done":true}', 'the in-flight request got its answer';
    is exit_status($pid, 40), 0, 'exit 0' or diag slurp($out);
    like slurp($out), qr/store_closed/;
};

subtest 'C11: a request exports a server span over OTLP/HTTP' => sub {
    my $listen = IO::Socket::INET->new(Listen => 5, LocalAddr => '127.0.0.1', LocalPort => 0, ReuseAddr => 1) or die;
    my $spool  = tempdir(CLEANUP => 1);
    my $receiver = fork // die;
    if ($receiver == 0) {
        my $n = 0;
        while (my $c = $listen->accept) {
            local $/ = "\r\n\r\n";
            my $head = <$c> // '';
            my ($len) = $head =~ /content-length:\s*(\d+)/i;
            my $body = '';
            read($c, $body, $len // 0) if $len;
            print $c "HTTP/1.1 200 OK\r\ncontent-length: 0\r\nconnection: close\r\n\r\n";
            close $c;
            # The Perl exporter sends OTLP/JSON gzip-compressed (observed): decompress, as a collector does.
            if ($head =~ /content-encoding:\s*gzip/i) {
                require IO::Uncompress::Gunzip;
                my $plain;
                IO::Uncompress::Gunzip::gunzip(\$body => \$plain);
                $body = $plain;
            }
            if ($head =~ m{/v1/traces}) { open my $f, '>', "$spool/span-" . $n++; print $f $body; close $f }
        }
        POSIX::_exit(0);
    }
    my ($port, $pid, $out) = start(OTEL_EXPORTER_OTLP_ENDPOINT => 'http://127.0.0.1:' . $listen->sockport);
    ok wait_ready($port, $pid), 'ready' or diag slurp($out);
    is((get($port, '/health'))[0], 200);
    kill 'TERM', $pid;
    is exit_status($pid, 40), 0, 'exit 0' or diag slurp($out);
    my $bodies = '';
    for (1 .. 100) {
        $bodies = join '', map { slurp($_) } glob "$spool/span-*";
        last if $bodies =~ m{GET /health};
        sleep 0.2;
    }
    like $bodies, qr/golden-perl-mojolicious/, 'the service is named' or diag slurp($out);
    like $bodies, qr{GET /health}, 'the span is named by the route';
    kill 'KILL', $receiver;
    waitpid $receiver, 0;
};

done_testing();
