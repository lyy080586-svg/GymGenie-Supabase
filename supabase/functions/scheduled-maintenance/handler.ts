export interface ScheduledMaintenanceDependencies {
  getCronSecret: () => string | undefined
  runMaintenance: () => Promise<unknown>
}

const allowedMethods = 'POST, OPTIONS'
const corsHeaders = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
  'Access-Control-Allow-Methods': allowedMethods,
}

function jsonResponse(body: unknown, status: number, extraHeaders: HeadersInit = {}) {
  return new Response(JSON.stringify(body), {
    status,
    headers: {
      'Content-Type': 'application/json',
      'Cache-Control': 'no-store',
      Allow: allowedMethods,
      ...corsHeaders,
      ...extraHeaders,
    },
  })
}

function hasValidBearerSecret(authorization: string | null, secret: string): boolean {
  if (!authorization?.startsWith('Bearer ')) return false

  const provided = authorization.slice('Bearer '.length)
  const expectedBytes = new TextEncoder().encode(secret)
  const providedBytes = new TextEncoder().encode(provided)
  let difference = expectedBytes.length ^ providedBytes.length
  const length = Math.max(expectedBytes.length, providedBytes.length)

  for (let index = 0; index < length; index += 1) {
    difference |= (expectedBytes[index] ?? 0) ^ (providedBytes[index] ?? 0)
  }

  return difference === 0
}

export function createScheduledMaintenanceHandler({
  getCronSecret,
  runMaintenance,
}: ScheduledMaintenanceDependencies) {
  return async (request: Request): Promise<Response> => {
    if (request.method === 'OPTIONS') {
      return new Response(null, {
        status: 204,
        headers: {
          ...corsHeaders,
          Allow: allowedMethods,
          'Cache-Control': 'no-store',
        },
      })
    }

    if (request.method !== 'POST') {
      return jsonResponse({ error: 'Method not allowed' }, 405)
    }

    const secret = getCronSecret()?.trim()
    if (!secret) {
      return jsonResponse({ error: 'Server configuration error' }, 503)
    }

    if (!hasValidBearerSecret(request.headers.get('Authorization'), secret)) {
      return jsonResponse({ error: 'Unauthorized' }, 401)
    }

    try {
      const result = await runMaintenance()
      return jsonResponse({ success: true, result }, 200)
    } catch {
      return jsonResponse({ error: 'Maintenance operation failed' }, 500)
    }
  }
}
