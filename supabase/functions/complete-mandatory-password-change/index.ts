// Supabase Edge Function: complete-mandatory-password-change
// Authoritative endpoint for users under mandatory password change to update their password
// and clear both app_metadata.must_change_password and user_metadata.must_change_password.
//
// Security invariants:
// 1. Requires valid authenticated user session (caller JWT).
// 2. Uses service_role client exclusively to mutate app_metadata, which clients cannot modify directly.
// 3. Validates new password strength before applying changes.
// 4. Atomically updates password and clears mandatory change flags.

import { createClient } from 'https://esm.sh/@supabase/supabase-js@2'

export function buildCorsHeaders(req?: Request): Record<string, string> {
  const requestedHeaders = req?.headers.get('Access-Control-Request-Headers')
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

interface CompletePasswordChangeRequest {
  new_password?: string
}

Deno.serve(async (req) => {
  const corsHeaders = buildCorsHeaders(req)

  if (req.method === 'OPTIONS') {
    return new Response('ok', { status: 200, headers: corsHeaders })
  }

  if (req.method !== 'POST') {
    return new Response(JSON.stringify({ error: 'Method not allowed' }), {
      status: 405,
      headers: { ...corsHeaders, Allow: 'POST, OPTIONS', 'Content-Type': 'application/json' },
    })
  }

  try {
    // 1. Authenticate caller session
    const authHeader = req.headers.get('Authorization')
    if (!authHeader) {
      return new Response(JSON.stringify({ error: 'Missing authorization header' }), {
        status: 401,
        headers: { ...corsHeaders, 'Content-Type': 'application/json' },
      })
    }

    const supabaseUrl = Deno.env.get('SUPABASE_URL') || ''
    const supabaseAnonKey = Deno.env.get('SUPABASE_ANON_KEY') || ''
    const supabaseServiceKey = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY') || ''

    if (!supabaseUrl || !supabaseServiceKey) {
      return new Response(JSON.stringify({ error: 'Server configuration error' }), {
        status: 500,
        headers: { ...corsHeaders, 'Content-Type': 'application/json' },
      })
    }

    const callerClient = createClient(supabaseUrl, supabaseAnonKey, {
      global: { headers: { Authorization: authHeader } },
    })

    const {
      data: { user: callerUser },
      error: userError,
    } = await callerClient.auth.getUser()

    if (userError || !callerUser) {
      return new Response(JSON.stringify({ error: 'Invalid or expired session' }), {
        status: 401,
        headers: { ...corsHeaders, 'Content-Type': 'application/json' },
      })
    }

    // 2. Parse and validate payload
    let body: CompletePasswordChangeRequest
    try {
      body = await req.json()
    } catch {
      return new Response(JSON.stringify({ error: 'Invalid JSON body' }), {
        status: 400,
        headers: { ...corsHeaders, 'Content-Type': 'application/json' },
      })
    }

    const newPassword = body.new_password?.trim()
    if (!newPassword || newPassword.length < 6) {
      return new Response(
        JSON.stringify({ error: 'Password must be at least 6 characters long' }),
        {
          status: 400,
          headers: { ...corsHeaders, 'Content-Type': 'application/json' },
        }
      )
    }

    // 3. Service role client to perform authoritative update
    const adminSupabase = createClient(supabaseUrl, supabaseServiceKey)

    // Fetch full user record to ensure latest metadata
    const { data: targetAuthUser, error: authUserError } =
      await adminSupabase.auth.admin.getUserById(callerUser.id)

    if (authUserError || !targetAuthUser?.user) {
      return new Response(JSON.stringify({ error: 'User account not found' }), {
        status: 404,
        headers: { ...corsHeaders, 'Content-Type': 'application/json' },
      })
    }

    const targetUser = targetAuthUser.user
    const existingUserMeta = targetUser.user_metadata || {}
    const existingAppMeta = targetUser.app_metadata || {}

    // 4. Update password and authoritatively clear mandatory flags
    const { error: updateError } = await adminSupabase.auth.admin.updateUserById(
      callerUser.id,
      {
        password: newPassword,
        app_metadata: {
          ...existingAppMeta,
          must_change_password: false,
        },
        user_metadata: {
          ...existingUserMeta,
          must_change_password: false,
          password_changed_at: new Date().toISOString(),
        },
      }
    )

    if (updateError) {
      return new Response(
        JSON.stringify({ error: `Failed to update password: ${updateError.message}` }),
        {
          status: 500,
          headers: { ...corsHeaders, 'Content-Type': 'application/json' },
        }
      )
    }

    // Optional: Also clear must_change_password in public.profiles if column exists
    try {
      await adminSupabase
        .from('profiles')
        .update({ must_change_password: false })
        .eq('id', callerUser.id)
    } catch {
      // Ignore if column doesn't exist on live DB
    }

    return new Response(
      JSON.stringify({
        success: true,
        message: 'Password updated successfully and mandatory change requirement cleared.',
        must_change_password: false,
      }),
      {
        status: 200,
        headers: { ...corsHeaders, 'Content-Type': 'application/json' },
      }
    )
  } catch (err: any) {
    console.error('[complete-mandatory-password-change] Unexpected error:', err)
    return new Response(
      JSON.stringify({ error: err?.message || 'An unexpected server error occurred' }),
      {
        status: 500,
        headers: { ...corsHeaders, 'Content-Type': 'application/json' },
      }
    )
  }
})

