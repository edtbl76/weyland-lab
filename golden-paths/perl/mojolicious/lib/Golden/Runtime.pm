package Golden::Runtime;

# The process's runtime: the settings, the store, the metrics, readiness and the log. The app reads the one it holds;
# the tests give it their own. script/golden_perl_mojolicious builds it from the env, opens it before serving and
# closes it after the drain. B268.
use Mojo::Base -base, -signatures;
use Golden::Metrics;
use Golden::Settings;
use Golden::Stores;

has [qw(settings store)];
has metrics => sub { Golden::Metrics->new };
has log     => sub { sub ($line) { local $| = 1; print STDOUT "$line\n" } };
has ready   => 0;

# C6 + C7 from the env: refuses a bad configuration before anything serves.
sub from_env ($class, $env) {
    return $class->new(settings => Golden::Settings->from_env($env), store => Golden::Stores::from_env($env));
}

sub write ($self, $line) { $self->log->($line) }

# C8: the store opens, then the service is ready.
sub open ($self) { $self->store->open; $self->ready(1); $self }

# C8: the graceful stop has begun; the service is no longer ready.
sub draining ($self) { $self->ready(0) }

sub close ($self) { $self->ready(0); $self->store->close }

1;
