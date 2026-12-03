/* The ItemStore on Postgres (libpq), the long tail's integration tier: Postgres only, by design (B268). Registered with
 * golden_register_postgres_store (items_backends.c); the image's build never contains it. */
#ifndef PGSTORE_H
#define PGSTORE_H

#include "golden.h"

/* The advisory-lock key the items migration holds; the same constant in every ecosystem ("golden"). */
#define PGSTORE_MIGRATION_LOCK 0x676F6C64656ELL

/* A Postgres store for url (a libpq connection URI); connects when opened. */
golden_store *pgstore_new(const char *url);

#endif
