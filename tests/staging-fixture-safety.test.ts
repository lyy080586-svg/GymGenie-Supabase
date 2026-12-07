import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { dirname, resolve } from 'node:path'
import { fileURLToPath } from 'node:url'
import test from 'node:test'

const root = resolve(dirname(fileURLToPath(import.meta.url)), '..')
const setup = readFileSync(resolve(root, 'supabase/staging_tests/01_staging_fixtures_setup.sql'), 'utf8')
const cleanup = readFileSync(resolve(root, 'supabase/staging_tests/06_staging_fixtures_cleanup.sql'), 'utf8')
const ownershipTag = 'v5_6_2_staging_harness'

test('fixture ID conflict preflight runs before every setup upsert', () => {
  const preflightStart = setup.indexOf('DO $fixture_ownership_preflight$')
  const preflightEnd = setup.indexOf('$fixture_ownership_preflight$;', preflightStart)
  const firstWrite = setup.indexOf('INSERT INTO auth.users')

  assert.ok(preflightStart >= 0, 'setup must include the ownership preflight')
  assert.ok(preflightEnd > preflightStart, 'ownership preflight must be complete')
  assert.ok(firstWrite > preflightEnd, 'all fixture writes must follow the preflight')

  const preflight = setup.slice(preflightStart, preflightEnd)
  assert.match(preflight, /u\.id = ANY\(v_fixture_ids\)/)
  assert.match(preflight, new RegExp(`raw_app_meta_data->>'gymgenie_test_fixture'.*<> '${ownershipTag}'`))
  assert.match(preflight, /Fixture ownership conflict in auth\.users/)
})

test('preflight rejects non-fixture profile and subprofile ID conflicts', () => {
  const preflight = setup.slice(
    setup.indexOf('DO $fixture_ownership_preflight$'),
    setup.indexOf('$fixture_ownership_preflight$;')
  )

  for (const table of ['public.profiles', 'public.trainer_profiles', 'public.trainee_profiles']) {
    assert.ok(preflight.includes(`FROM ${table} AS`), `${table} must be ownership-checked`)
    assert.ok(preflight.includes(`Fixture ownership conflict in ${table}`), `${table} conflict must abort`)
  }
  assert.match(preflight, /public\.trainer_assignments AS ta/)
  assert.match(preflight, /reserved assignment ID/)
})

test('cleanup is limited to this harness tag and its fixed fixture account IDs', () => {
  const authSelection = cleanup.slice(cleanup.indexOf('SELECT array_agg'), cleanup.indexOf(';', cleanup.indexOf('SELECT array_agg')))
  assert.match(authSelection, /raw_app_meta_data->>'gymgenie_test_fixture'\s*=\s*'v5_6_2_staging_harness'/)
  assert.match(authSelection, /id\s*=\s*ANY\(ARRAY\[/)
  assert.match(cleanup, /DELETE FROM auth\.users WHERE id = ANY\(v_test_ids\)/)
})

test('cleanup deletes only the exact fixture assignment, not all related assignments', () => {
  const assignmentDelete = cleanup.slice(
    cleanup.indexOf('DELETE FROM public.trainer_assignments'),
    cleanup.indexOf(';', cleanup.indexOf('DELETE FROM public.trainer_assignments'))
  )

  assert.match(assignmentDelete, /id\s*=\s*'a0000000-0000-0000-0000-000000000010'::uuid/)
  assert.match(assignmentDelete, /trainer_id\s*=\s*'a0000000-0000-0000-0000-000000000002'::uuid/)
  assert.match(assignmentDelete, /trainee_id\s*=\s*'a0000000-0000-0000-0000-000000000005'::uuid/)
  assert.doesNotMatch(assignmentDelete, /\bOR\b/i)
})

test('cleanup refuses to delete a fixture account with an unexpected assignment', () => {
  const preflightStart = cleanup.indexOf('IF EXISTS (', cleanup.indexOf('IF v_test_ids'))
  const firstDelete = cleanup.indexOf('DELETE FROM public.trainer_assignments')
  const assignmentPreflight = cleanup.slice(preflightStart, firstDelete)

  assert.ok(preflightStart >= 0, 'cleanup must check related assignments')
  assert.ok(firstDelete > preflightStart, 'assignment checks must precede all cleanup writes')
  assert.match(assignmentPreflight, /ta\.trainer_id = ANY\(v_test_ids\) OR ta\.trainee_id = ANY\(v_test_ids\)/)
  assert.match(assignmentPreflight, /Fixture cleanup refused/)
})

test('cleanup validates fixture identities and profiles before deleting any data', () => {
  const firstDelete = cleanup.indexOf('DELETE FROM public.trainer_assignments')
  const preflight = cleanup.slice(0, firstDelete)

  assert.ok(firstDelete > 0, 'cleanup must include its scoped writes')
  assert.match(preflight, /JOIN \(VALUES[\s\S]*staging_test_owner_v56@staging\.gymgenie\.internal/)
  assert.match(preflight, /u\.raw_app_meta_data->>'role' IS DISTINCT FROM expected\.role/)
  assert.match(preflight, /p\.email IS DISTINCT FROM u\.email/)
  assert.match(preflight, /Fixture cleanup refused: a tagged account does not match/)
  assert.match(preflight, /Fixture cleanup refused: a profile does not match/)
})
