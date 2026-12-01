package Golden::Metrics;

# C5 plus the minimal contract's hello counter, as Prometheus text exposition written by hand: Perl's Prometheus
# client libraries are stale (Prometheus::Tiny's last release is 2023), and the format is a few lines. B268.
use Mojo::Base -base, -signatures;

my @BUCKETS = (0.005, 0.01, 0.025, 0.05, 0.1, 0.25, 0.5, 1, 2.5, 5, 10);

has hello    => 0;
has requests => sub { {} };    # route => status => count
has latency  => sub { {} };    # route => {buckets => [...], sum, count}

sub hit_hello ($self) { $self->hello($self->hello + 1) }

# One request under its route template ("unmatched" when no route matched).
sub observe ($self, $route, $status, $seconds) {
    $self->requests->{$route}{$status}++;
    my $h = $self->latency->{$route} //= {buckets => [(0) x @BUCKETS], sum => 0, count => 0};
    $seconds <= $BUCKETS[$_] and $h->{buckets}[$_]++ for 0 .. $#BUCKETS;
    $h->{sum} += $seconds;
    $h->{count}++;
}

sub render ($self) {
    my @out = ('# HELP golden_hello_requests_total Calls to the demo /hello endpoint',
        '# TYPE golden_hello_requests_total counter', 'golden_hello_requests_total ' . $self->hello,
        '# HELP http_requests_total HTTP requests by route template and status', '# TYPE http_requests_total counter');
    for my $route (sort keys %{$self->requests}) {
        push @out, qq(http_requests_total{route="$route",status="$_"} $self->{requests}{$route}{$_})
            for sort keys %{$self->requests->{$route}};
    }
    push @out, '# HELP http_request_duration_seconds HTTP request latency by route template',
        '# TYPE http_request_duration_seconds histogram';
    for my $route (sort keys %{$self->latency}) {
        my $h = $self->latency->{$route};
        push @out, qq(http_request_duration_seconds_bucket{route="$route",le="$BUCKETS[$_]"} $h->{buckets}[$_])
            for 0 .. $#BUCKETS;
        push @out, qq(http_request_duration_seconds_bucket{route="$route",le="+Inf"} $h->{count}),
            qq(http_request_duration_seconds_sum{route="$route"} $h->{sum}),
            qq(http_request_duration_seconds_count{route="$route"} $h->{count});
    }
    return join("\n", @out) . "\n";
}

1;
