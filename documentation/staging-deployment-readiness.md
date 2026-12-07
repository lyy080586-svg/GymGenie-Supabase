# GymGenie Supabase Deployment Readiness — Existing Project Only

## Deployment boundary

This document prepares a cautious deployment plan for the existing project only. The user has prohibited creating a second project and has designated `vtnbgglioywcfedfskai` as the only target. Treat it as production-sensitive. The Web and Mobile local environment URLs both resolve to that reference. This does not establish the project's staging/production label or prove that the CLI is linked to it.

The source directory has no `supabase/config.toml`. The machine has no Supabase CLI or Deno executable, and no Supabase credentials are available in the current process environment. Remote migration history, project resources, deployed function versions, secrets, backups, and Deno compilation therefore remain unverified. No remote operations were performed. Do not deploy until a read-only review of the exact existing project and a complete plan have been presented and explicitly approved.

## SQL inventory

The original `supabase/migrations` directory contained 30 SQL files: 15 forward migrations, 12 rollback scripts, and 3 verification scripts. The rollback and verification scripts have been moved out of the CLI migration directory without changing their names or contents. The 15 forward migration files were not renamed or edited. The six staging test scripts remain in `supabase/staging_tests`; `schema.sql` and `seed.sql` remain separate reference/seed assets and are not part of the proposed migration push.

### Forward migration order and dependency map

This is the proposed order for a newly created, empty staging database. Dependencies are inferred from the SQL source. It is not a claim about what has been applied to any existing project.

| Order | Migration | Main objects / dependency |
|---|---|---|
| 1 | `00001_initial_schema.sql` | Roles, core gym/profile/subscription/workout/nutrition/chat tables and baseline helpers; foundation for all later files. |
| 2 | `00002_automation_and_retention.sql` | Subscription-expiration, monthly summaries, retention cleanup, and `run_daily_maintenance()`; depends on the core tables from 00001. |
| 3 | `00003_storage_policies.sql` | Storage buckets and object policies; establishes avatar and progress-photo access. |
| 4 | `00004_secure_profiles_and_grants.sql` | Profile helper/view behavior and narrowed table grants; depends on the tables and chat objects from 00001. |
| 5 | `00005_v4_6_security_remediation.sql` | Active-user checks, trainer assignment/status RPCs, directories, conversation RPCs, and profile policies; depends on 00001/00004 objects. |
| 6 | `00006_v4_7_security_gap_closure.sql` | Subscription/history policies and conversation/profile access corrections; depends on the helpers and policies established by 00005. |
| 7 | `00007_v4_8_security_hardening.sql` | Conversation member view and storage-policy hardening; builds on 00005–00006. |
| 8 | `00008_v4_9_critical_corrections.sql` | Active-user policy corrections across protected tables; depends on 00005–00007 helpers and schema. |
| 9 | `00009_v5_0_concurrency_and_storage_hardening.sql` | Account-status transition columns and initial transition RPC; depends on `profiles` and storage from earlier migrations. |
| 10 | `00010_v5_1_durable_transitions_and_rls.sql` | Durable status transitions, commit/abort RPCs, and profile RLS; extends 00009. |
| 11 | `00011_v5_2_state_machine_and_reconciliation.sql` | Audit table and status state-machine/reconciliation RPCs; depends on transition state from 00009–00010. |
| 12 | `00012_v5_3_auth_timeout_and_reconciliation_integrity.sql` | Audit integrity/timeout fields and revised reconciliation signatures; extends 00011. |
| 13 | `00013_v5_4_trusted_reconciliation_and_audit.sql` | Service-role-only reconciliation and audit grants; extends the 00011–00012 state model. |
| 14 | `00014_v5_5_complete_auth_verification.sql` | Complete Auth-state verification, revised transition/reconciliation signatures and grants; extends 00013. |
| 15 | `00015_v5_6_owner_visibility_and_provisioning.sql` | Owner visibility and trusted provisioning/signup-trigger behavior; depends on the profile, role, and security model from 00001–00014. |

### Rollback scripts (not for automatic migration execution)

These files are now in `supabase/rollback/` and must only be selected deliberately after reviewing their preconditions and effects:

- `00004_rollback_option_a.sql`
- `00005_v4_6_rollback_option_a.sql`
- `00006_v4_7_rollback_option_a.sql`
- `00007_v4_8_rollback_safe.sql`
- `00008_v4_9_rollback.sql`
- `00009_v5_0_rollback.sql`
- `00010_v5_1_rollback.sql`
- `00011_v5_2_rollback.sql`
- `00012_v5_3_rollback.sql`
- `00013_v5_4_rollback.sql`
- `00014_v5_5_rollback.sql`
- `00015_v5_6_rollback.sql`

Some rollback scripts contain destructive `DROP` operations or restore prior function definitions. They were not executed.

### Verification scripts (not migrations)

These files are now in `supabase/verification/` and are not to be applied as migrations:

- `00013_verify_catalog_security.sql`
- `00014_verify_privilege_boundaries.sql`
- `00015_verify_rls_boundaries.sql`

Review verifier assumptions against the newly deployed object and policy names before execution. In particular, run the RLS verifier only after the schema and policy definitions are confirmed to match its checks.

### Unresolved migration history risk

The current `supabase/migrations/` directory contains exactly one forward migration for each version `00001` through `00015`; rollback and verification scripts are outside that directory. All migration filenames and contents are preserved. The local version collision is resolved without renumbering a migration. The existing project's remote history is unavailable, so no file can be classified as pending or applied. Compare the remote migration-history rows and live schema with the local files before any deployment. A matching version number alone does not prove matching SQL contents. Do not repair or overwrite remote history based only on local filenames.

### Changes needing explicit remote comparison

- `00004` backfills `conversations.direct_user_pair` from existing conversation members and creates a uniqueness index. Confirm duplicate/incomplete direct conversations and index preconditions before treating it as safe.
- `00007` drops `conversation_member_profiles` with `CASCADE` and recreates it. Inventory dependencies first; this has a wider blast radius than a simple view replacement.
- `00012` backfills audit target IDs, makes the new column non-null, changes `profile_id` nullability, and replaces a foreign key. Confirm every existing audit row satisfies the new constraint.
- `00013` and `00014` drop old `reconcile_account_status` function signatures before defining replacements. Confirm dependent callers and grants, and preserve the existing function definition/signature until a replacement is ready.
- Other `DROP POLICY` and `DROP TRIGGER` statements are replacement steps, but still change live access controls and trigger behavior. Review effective before/after policies and grants in the actual database.
- Retention `DELETE` statements in `00002` are inside the maintenance function body; applying the migration defines the function but does not itself invoke its retention job. Do not invoke maintenance as a deployment test.

No migration is currently confirmed pending. These items are review flags, not authorization to apply or skip a migration.

## Edge Function inventory and security

| Function | Local source/dependencies | Authorization and required environment names |
|---|---|---|
| `toggle-account-status` | `index.ts`, local `authStateValidator.ts`, Supabase JS remote import | Requires caller bearer session and active-owner profile check; uses status transition/reconciliation RPCs. Environment names: `SUPABASE_URL`, `SUPABASE_ANON_KEY`, `SUPABASE_SERVICE_ROLE_KEY`. |
| `create-staff-account` | `index.ts`, Supabase JS remote import | Requires caller bearer session and active-owner profile check; provisions staff server-side and includes compensation handling. Environment names: `SUPABASE_URL`, `SUPABASE_ANON_KEY`, `SUPABASE_SERVICE_ROLE_KEY`. This is the Web frontend's staff-provisioning invocation. |
| `create-coach` | `index.ts`, Supabase JS remote import | Requires caller bearer session and active-owner profile check; has its own provisioning/compensation path. Environment names: `SUPABASE_URL`, `SUPABASE_ANON_KEY`, `SUPABASE_SERVICE_ROLE_KEY`. No Web invocation was found in the local source scan. |
| `scheduled-maintenance` | `index.ts` plus new local `handler.ts`, Supabase JS remote import | Now requires a configured `CRON_SECRET` and matching bearer value before calling `run_daily_maintenance()`. Also requires `SUPABASE_URL` and `SUPABASE_SERVICE_ROLE_KEY`. Only POST is accepted; OPTIONS returns without invoking the RPC. |

The three owner functions retain their existing CORS origin behavior and reject non-POST requests. CORS is not authorization; each function checks identity and owner/active status. `scheduled-maintenance` fails closed when `CRON_SECRET` is absent and returns CORS headers for preflight and responses. Service-role use remains server-side. No function was deployed or remotely tested. Deno compilation and platform secret state are unverified because Deno and the Supabase CLI are unavailable locally.

Required function environment/secret names (names only):

- `SUPABASE_URL`
- `SUPABASE_ANON_KEY`
- `SUPABASE_SERVICE_ROLE_KEY`
- `CRON_SECRET` (custom, mandatory for `scheduled-maintenance`)

Verify required secret names in the existing project's function settings without reading their values. Do not place a service-role value in Web or Mobile source or environment files. Before considering a `CRON_SECRET` change, verify how the scheduled caller supplies it and plan the function/caller update together; do not rotate or overwrite any secret before explicit approval.

## Fixture safety

`01_staging_fixtures_setup.sql` performs an ownership preflight before its first write. It refuses reserved Auth IDs whose `raw_app_meta_data.gymgenie_test_fixture` tag is absent or differs from this harness; it also refuses orphaned/non-fixture profile and subprofile ID collisions and a conflicting trainer-assignment ID/relationship. Existing IDs are only eligible for idempotent upsert when positive same-harness ownership is present.

`06_staging_fixtures_cleanup.sql` selects only the six fixed fixture IDs carrying this harness's exact tag. Before deleting anything, it refuses cleanup if any unexpected trainer assignment references those accounts. Assignment cleanup is constrained to the harness's exact assignment ID, trainer ID, trainee ID, and selected tagged fixture IDs. These scripts are staging-only artifacts: do not run fixture setup or cleanup against the existing project, and do not deploy them.

The safety tests are static SQL-contract tests. They verify guard placement, conflict rejection clauses, exact tag/ID scoping, and assignment bounds. They do not execute PostgreSQL or prove remote RLS behavior. Fixture setup and cleanup have not been run.

## Local validation and limits

- `scheduled-maintenance` tests: 6 passed, covering missing configuration, absent/invalid credentials, valid credentials, method restrictions, CORS headers, and RPC error response behavior.
- Fixture-safety tests: 6 passed, checking setup ownership guards and cleanup identity/relationship bounds structurally.
- Web TypeScript build check (`npx tsc -b`): passed. Web lint completed with existing warnings.
- Web production build: blocked by an unloadable Tailwind native binding and a Windows process-spawn restriction in this environment.
- Flutter analysis: did not complete after 60 seconds without output and was stopped. Flutter tests were not run.
- SQL syntax and database behavior were not executed because no local PostgreSQL/psql runtime is installed.
- No fixture scripts or database tests were run. Remote health check could not connect from this environment; no remote schema, history, secrets, or function inventory could be verified.

## Safe plan for the existing project (no remote writes yet)

1. In the Supabase Dashboard, verify that the selected project's reference in the dashboard URL and Project Settings → General is exactly `vtnbgglioywcfedfskai`. Also verify its environment label with the project owner/organization inventory; do not infer staging versus production from its URL or a successful health response.
2. Obtain authorized read-only access and inspect migration history, live schema/catalog objects, RLS policies, grants, deployed Edge Function inventory/versions, and function secret names. Do not read or report secret values. Compare live state against every local forward migration and function source.
3. Create a provider-supported database backup or restore point before considering any write. Verify its timestamp and project reference, and verify the restore procedure in an isolated safe environment. Record backup retention and restore limitations.
4. Prepare an exact migration plan from the verified difference only. State why each migration is pending, its dependencies, destructive or data-transforming statements, rollback limits, and verification query. Exclude rollback scripts, verification scripts, `schema.sql`, `seed.sql`, and staging fixtures from any automatic migration push.
5. Prepare an exact Edge Function plan from the remote function inventory and frontend invocation names. Confirm complete local dependencies and required secret names. Configure a missing `CRON_SECRET` through the provider's secret manager only after approval; never put its value in source or logs.
6. Present backup evidence, migration order, function order, secret requirements, reversible/irreversible changes, risks, and verification steps for explicit user review and approval. Stop here until approval is given.
7. After approval only, apply reviewed pending migrations and deploy reviewed functions to the explicitly verified `vtnbgglioywcfedfskai` reference. Do not create another project, run fixture setup or cleanup, or change real user records as part of testing.
8. Verify database and function behavior read-only where possible. Use safe authenticated accounts dedicated to testing. If none exist, report owner/trainer/trainee or activation tests as blocked instead of modifying real users.

Supabase documents the project reference in the Dashboard URL and the linked project's migration-history comparison in its [environment guide](https://supabase.com/docs/guides/deployment/managing-environments) and [database migration guide](https://supabase.com/docs/guides/deployment/database-migrations).
