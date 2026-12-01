package Golden::Http;

# The HTTP-side rules: the request id and access-log line (C4), the query and id rules (C2), a route's template.
# B268.
use Mojo::Base -strict, -signatures;
use Mojo::JSON qw(encode_json);
use Mojo::Util qw(md5_sum);
use Golden::ApiError;

# The id to use: the one sent, or a new 32-hex one.
sub request_id ($sent) {
    return $sent if length($sent // '');
    open my $r, '<:raw', '/dev/urandom' or die "no /dev/urandom: $!";
    read $r, my $bytes, 16;
    return unpack 'H*', $bytes;
}

# Mojo::JSON escapes "/" as "\/" (valid JSON, but not the line every ecosystem writes): undo it for the log lines.
sub _json ($value) { encode_json($value) =~ s{\\/}{/}gr }

# C4's JSON access-log line, in the order every ecosystem writes it (a hash would not keep it).
sub access_line ($method, $path, $status, $request_id, $seconds) {
    my $ms = sprintf '%.3f', $seconds * 1000;
    $ms =~ s/0+\z//; $ms =~ s/\.\z/.0/;
    return '{"method":' . _json($method) . ',"path":' . _json($path) . ",\"status\":$status,"
        . '"request_id":' . _json($request_id) . ",\"duration_ms\":$ms}";
}

# The log line for an unhandled error (its detail never reaches the client).
sub error_line ($request_id, $error) {
    my $detail = "$error";
    $detail =~ s/\s+\z//;
    return _json({event => 'unhandled_error', request_id => $request_id, error => $detail});
}

# C2's rule for a query parameter: the default when absent, else an int in [low, high] or a 422 naming it.
sub int_param ($name, $raw, $default, $low, $high) {
    return $default unless defined $raw;
    die Golden::ApiError->invalid({field => $name, message => 'must be an integer'}) unless $raw =~ /\A-?[0-9]+\z/;
    die Golden::ApiError->invalid({field => $name, message => "must be between $low and $high"})
        if $raw < $low || $raw > $high;
    return 0 + $raw;
}

# C2's rule for the path id: a positive integer or a 422 naming it.
sub item_id ($raw) {
    die Golden::ApiError->invalid({field => 'id', message => 'must be a positive integer'})
        unless ($raw // '') =~ /\A[0-9]+\z/ && $raw >= 1;
    return 0 + $raw;
}

# A Mojolicious route pattern in the contract's form: "/items/:id" -> "/items/{id}"; no route is "unmatched".
sub template ($pattern) {
    return 'unmatched' unless defined $pattern && length $pattern;
    (my $t = $pattern) =~ s/:(\w+)/{$1}/g;
    return $t;
}

1;
