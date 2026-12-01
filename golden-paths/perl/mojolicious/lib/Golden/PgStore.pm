package Golden::PgStore;

# The ItemStore on Postgres (Mojo::Pg over DBD::Pg), the long tail's integration tier: Postgres only, by design (B268;
# the catalog: matrix cost without lab value for Valkey, Kafka and S3). Loaded only when GOLDEN_DATABASE_URL is set,
# and only where the cpanfile's `integration` feature is installed (never in the image). Proven against a real Postgres
# (integration/, the integration-perl CI step), never a mock.
use Mojo::Base -base, -signatures;
use Mojo::Pg;

# The advisory-lock key the items migration holds; the same constant in every ecosystem's store ("golden").
our $MIGRATION_LOCK = 113728257549678;    # 0x676F6C64656E ("golden"); decimal, as Perl warns a 48-bit hex literal is non-portable

my $ITEMS_TABLE = <<'SQL';
CREATE TABLE IF NOT EXISTS items (
    id   BIGSERIAL PRIMARY KEY,
    name TEXT NOT NULL CHECK (char_length(name) BETWEEN 1 AND 64),
    tags TEXT[] NOT NULL DEFAULT '{}'
)
SQL

has 'url';
has 'pg';

sub open ($self) {
    (my $url = $self->url) =~ s{\Apostgresql://}{postgresql://};
    $self->pg(Mojo::Pg->new($url)->max_connections(1));
    $self->migrate;
    return 1;
}

# Creates the items table under a transaction-scoped advisory lock: replicas that open at the same moment queue behind
# one another, because CREATE TABLE IF NOT EXISTS alone races (23505 / 42P07). Released at commit.
sub migrate ($self) {
    my $db = $self->pg->db;
    my $tx = $db->begin;
    $db->query('SET LOCAL client_min_messages TO warning');
    $db->query('SELECT pg_advisory_xact_lock(?)', $MIGRATION_LOCK);
    $db->query($ITEMS_TABLE);
    $tx->commit;
}

sub close ($self) {
    $self->pg->db->disconnect if $self->pg;
    $self->pg(undef);
    return 1;
}

sub _db ($self) { ($self->pg // die "postgres: not open\n")->db }

sub create ($self, $name, $tags) {
    return $self->_db->query('INSERT INTO items (name, tags) VALUES (?, ?) RETURNING id, name, tags', $name, $tags)
        ->hash;
}

sub get ($self, $id) {
    return $self->_db->query('SELECT id, name, tags FROM items WHERE id = ?', $id)->hash;
}

sub list ($self, $limit, $offset) {
    return $self->_db->query('SELECT id, name, tags FROM items ORDER BY id LIMIT ? OFFSET ?', $limit, $offset)
        ->hashes->to_array;
}

1;
