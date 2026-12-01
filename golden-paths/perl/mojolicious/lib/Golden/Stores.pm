package Golden::Stores;

# C7: the store the env asks for. A configured backend without the integration packages (Mojo::Pg and DBD::Pg, the
# cpanfile's `integration` feature, never installed in the image) is a startup failure, never a silent fallback to
# memory. B268.
use Mojo::Base -strict, -signatures;
use Golden::Store;

our $WITHOUT_BACKENDS = 'GOLDEN_DATABASE_URL is set but the integration packages are not installed';

# What the backend needs and this install lacks.
sub missing_backends () {
    # require by file path in a block eval (a string eval would compile code from a string)
    return grep { (my $file = "$_.pm") =~ s{::}{/}g; !eval { require $file; 1 } } qw(Mojo::Pg DBD::Pg);
}

sub from_env ($env) {
    return Golden::Store->new unless length($env->{GOLDEN_DATABASE_URL} // '');
    my @missing = missing_backends();
    die "$WITHOUT_BACKENDS (missing: @missing)\n" if @missing;
    require Golden::PgStore;
    return Golden::PgStore->new(url => $env->{GOLDEN_DATABASE_URL});
}

1;
