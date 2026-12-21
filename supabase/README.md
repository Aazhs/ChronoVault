# ChronoVault Supabase project

```
supabase/
  config.toml            Supabase CLI project config (project_id "chronovault")
  migrations/            Ordered SQL migrations (schema, triggers, RLS, storage, realtime, RPC)
  seed.sql               Demo user/workspace/versions (from contracts/fixtures/operations.json)
  tests/                 Plain-SQL test suite + test-only Supabase stubs
    run_local.sh         Creates a cv_test_* database, runs everything, drops it
```

Apply to a local stack: `supabase start && supabase db reset` (runs migrations, then `seed.sql`).
Run the SQL tests without Docker/Supabase: see `docs/supabase.md`
(`PGHOST=... PGPORT=... PGUSER=postgres supabase/tests/run_local.sh`).

Full documentation (schema, RLS model, storage layout, RPC contracts): `docs/supabase.md`.
`tests/stubs/supabase_stubs.sql` is test-only and must never be applied to a real project.
