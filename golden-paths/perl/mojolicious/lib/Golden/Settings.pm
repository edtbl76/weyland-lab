package Golden::Settings;

# C6: configuration read and VALIDATED once, at startup, so a bad value stops the service before it serves. B268.
use Mojo::Base -base, -signatures;

our $DEFAULT_GREETING = 'hello, weyland';
our $EMPTY_GREETING   = 'GOLDEN_GREETING must not be empty';

has 'greeting';

sub from_env ($class, $env) {
    my $greeting = $env->{GOLDEN_GREETING} // $DEFAULT_GREETING;
    die "$EMPTY_GREETING\n" if $greeting =~ /\A\s*\z/;
    return $class->new(greeting => $greeting);
}

1;
