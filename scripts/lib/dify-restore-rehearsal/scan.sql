-- B273 (EMA-380): builds ONE query that lists every encrypted credential in a Dify database, as (tbl, tenant, token).
-- Dify's local key provider stores each encrypted value as base64("HYBRID:" + RSA-wrapped AES key + ciphertext), and
-- base64 of "HYBRID:" always begins "SFlCUklEO". So instead of a hand-kept list of credential columns, scan every
-- text/json column of every table that has a tenant_id. A new credential table in a later Dify is covered with no edit.
-- Used twice, so the restored count and the live count come from the same definition:
--   live:     scripts/dify-restore-rehearsal.sh wraps it in count(*) and runs it with psql \gexec (read-only)
--   restored: scripts/lib/dify-restore-rehearsal/check.py runs it, then decrypts each token through Dify's own code
-- NO trailing semicolon: callers embed this as a scalar subquery.
select string_agg(format(
         'select %L::text as tbl, t.tenant_id::text as tenant, m[1] as token from %I t, regexp_matches(t.%I::text, %L, %L) m',
         c.table_name, c.table_name, c.column_name, 'SFlCUklEO[A-Za-z0-9+/=]+', 'g'),
       ' union all ' order by c.table_name, c.column_name)
from information_schema.columns c
join information_schema.tables b
  on b.table_schema = c.table_schema and b.table_name = c.table_name and b.table_type = 'BASE TABLE'
where c.table_schema = 'public'
  and c.data_type in ('text', 'character varying', 'json', 'jsonb')
  and exists (select 1 from information_schema.columns k
              where k.table_schema = 'public' and k.table_name = c.table_name and k.column_name = 'tenant_id')
