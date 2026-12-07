import assert from 'node:assert/strict'
import test from 'node:test'
import { createScheduledMaintenanceHandler } from '../supabase/functions/scheduled-maintenance/handler.ts'

const configuredSecret = 'unit-test-only-secret'

function request(method = 'POST', authorization?: string) {
  return new Request('https://local.test/functions/v1/scheduled-maintenance', {
    method,
    headers: authorization ? { Authorization: authorization } : undefined,
  })
}

test('missing CRON_SECRET fails closed without invoking maintenance', async () => {
  let calls = 0
  const handler = createScheduledMaintenanceHandler({
    getCronSecret: () => undefined,
    runMaintenance: async () => {
      calls += 1
      return null
    },
  })

  const response = await handler(request('POST', `Bearer ${configuredSecret}`))
  assert.equal(response.status, 503)
  assert.equal(calls, 0)
})

test('invalid and absent credentials fail closed without invoking maintenance', async () => {
  let calls = 0
  const handler = createScheduledMaintenanceHandler({
    getCronSecret: () => configuredSecret,
    runMaintenance: async () => {
      calls += 1
      return null
    },
  })

  const absent = await handler(request())
  const invalid = await handler(request('POST', 'Bearer wrong-test-value'))
  assert.equal(absent.status, 401)
  assert.equal(invalid.status, 401)
  assert.equal(calls, 0)
})

test('valid credentials authorize exactly one maintenance RPC', async () => {
  let calls = 0
  const handler = createScheduledMaintenanceHandler({
    getCronSecret: () => configuredSecret,
    runMaintenance: async () => {
      calls += 1
      return { processed: 3 }
    },
  })

  const response = await handler(request('POST', `Bearer ${configuredSecret}`))
  assert.equal(response.status, 200)
  assert.deepEqual(await response.json(), { success: true, result: { processed: 3 } })
  assert.equal(calls, 1)
})

test('non-POST methods and preflight never invoke maintenance', async () => {
  let calls = 0
  const handler = createScheduledMaintenanceHandler({
    getCronSecret: () => configuredSecret,
    runMaintenance: async () => {
      calls += 1
      return null
    },
  })

  const getResponse = await handler(request('GET', `Bearer ${configuredSecret}`))
  const optionsResponse = await handler(request('OPTIONS'))
  assert.equal(getResponse.status, 405)
  assert.equal(getResponse.headers.get('Allow'), 'POST, OPTIONS')
  assert.equal(optionsResponse.status, 204)
  assert.equal(optionsResponse.headers.get('Access-Control-Allow-Origin'), '*')
  assert.equal(
    optionsResponse.headers.get('Access-Control-Allow-Headers'),
    'authorization, x-client-info, apikey, content-type',
  )
  assert.equal(optionsResponse.headers.get('Access-Control-Allow-Methods'), 'POST, OPTIONS')
  assert.equal(getResponse.headers.get('Access-Control-Allow-Origin'), '*')
  assert.equal(calls, 0)
})

test('CORS headers are present on authentication and configuration failures', async () => {
  const missingSecretHandler = createScheduledMaintenanceHandler({
    getCronSecret: () => undefined,
    runMaintenance: async () => null,
  })
  const missingSecret = await missingSecretHandler(request('POST'))
  const unauthorizedHandler = createScheduledMaintenanceHandler({
    getCronSecret: () => configuredSecret,
    runMaintenance: async () => null,
  })
  const unauthorized = await unauthorizedHandler(request('POST'))

  assert.equal(missingSecret.status, 503)
  assert.equal(unauthorized.status, 401)
  assert.equal(missingSecret.headers.get('Access-Control-Allow-Origin'), '*')
  assert.equal(unauthorized.headers.get('Access-Control-Allow-Origin'), '*')
})

test('RPC failures return a generic error and do not expose backend details', async () => {
  const handler = createScheduledMaintenanceHandler({
    getCronSecret: () => configuredSecret,
    runMaintenance: async () => {
      throw new Error('private backend detail')
    },
  })

  const response = await handler(request('POST', `Bearer ${configuredSecret}`))
  assert.equal(response.status, 500)
  assert.deepEqual(await response.json(), { error: 'Maintenance operation failed' })
})
