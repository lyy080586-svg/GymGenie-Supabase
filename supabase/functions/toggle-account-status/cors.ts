// CORS Header Construction for GymGenie Supabase Edge Functions
// Dynamically inspects request headers to allow browser preflight requests.

export function buildCorsHeaders(
  req?: Request | { headers: { get: (name: string) => string | null } }
): Record<string, string> {
  const requestedHeaders = req?.headers?.get('Access-Control-Request-Headers')
  const defaultHeaders = 'authorization, x-client-info, apikey, content-type'

  let allowHeaders = defaultHeaders
  if (requestedHeaders) {
    const headerSet = new Set(defaultHeaders.split(', ').map((h) => h.trim().toLowerCase()))
    for (const h of requestedHeaders.split(',')) {
      const trimmed = h.trim().toLowerCase()
      if (trimmed) headerSet.add(trimmed)
    }
    allowHeaders = Array.from(headerSet).join(', ')
  }

  return {
    'Access-Control-Allow-Origin': '*',
    'Access-Control-Allow-Methods': 'POST, OPTIONS',
    'Access-Control-Allow-Headers': allowHeaders,
    'Access-Control-Max-Age': '86400',
  }
}

export const corsHeaders = buildCorsHeaders()

