package Golden::Store;

# C7's default store: in memory, alive as long as the process. B268.
use Mojo::Base -base, -signatures;

has items  => sub { [] };
has closed => 0;

sub open ($self)  { $self->closed(0); 1 }
sub close ($self) { $self->closed(1); 1 }

sub create ($self, $name, $tags) {
    my $item = {id => scalar(@{$self->items}) + 1, name => $name, tags => [@$tags]};
    push @{$self->items}, $item;
    return $item;
}

sub get ($self, $id) { $self->items->[$id - 1] }

sub list ($self, $limit, $offset) {
    my @items = @{$self->items};
    return [grep {defined} @items[$offset .. $offset + $limit - 1]];
}

1;
