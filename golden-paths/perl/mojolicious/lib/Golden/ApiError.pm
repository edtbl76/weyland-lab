package Golden::ApiError;

# C3: an error the envelope carries as-is. Routes `die` one; GoldenPerlMojolicious answers it. B268.
use Mojo::Base -base, -signatures;

has [qw(status code message)];
has fields => sub { [] };

sub invalid ($class, @fields) {
    $class->new(status => 422, code => 'validation_failed', message => 'the request is invalid', fields => \@fields);
}
sub not_found ($class, $message) { $class->new(status => 404, code => 'not_found', message => $message) }
sub not_ready ($class) { $class->new(status => 503, code => 'not_ready', message => 'the service is starting') }
sub internal ($class)  { $class->new(status => 500, code => 'internal', message => 'internal error') }

# C3's one error shape: {"error": {code, message, request_id[, fields]}}.
sub envelope ($self, $request_id) {
    my %body = (code => $self->code, message => $self->message, request_id => $request_id);
    $body{fields} = $self->fields if @{$self->fields};
    return {error => \%body};
}

1;
