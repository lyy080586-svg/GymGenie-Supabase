# GymGenie Supabase source

This directory holds the local source for GymGenie's existing Supabase backend. It is kept separate from the Web and Mobile application repositories and does not need to be deployed alongside either app.

## Contents

- `supabase/migrations/`: forward database migrations.
- `supabase/rollback/` and `supabase/verification/`: separately classified rollback and read-only verification SQL.
- `supabase/functions/`: existing Edge Functions.
- `supabase/schema.sql` and `supabase/seed.sql`: schema reference and seed script.
- `documentation/`: preserved project and database documentation.

No Supabase project credentials are stored in this directory. No `config.toml` was present in the original source, so one was not added. Web and Mobile have separate Supabase clients and environment-variable names; the current local `.env.local` and `.env` URLs both resolve to project reference `vtnbgglioywcfedfskai`. This only confirms local configuration, not whether the remote project is staging or production.

This source directory has no Git repository initialized.
