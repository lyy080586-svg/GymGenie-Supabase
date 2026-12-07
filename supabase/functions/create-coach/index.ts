// Supabase Edge Function: create-coach
// Secure endpoint for Gym Owners to provision new trainer/coach accounts.
// Enforces caller authentication, gym owner role verification, and admin provisioning.

import { createClient } from 'https://esm.sh/@supabase/supabase-js@2'

/**
 * Constructs dynamic CORS headers matching browser request headers.
 */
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

    // 1. Verify caller identity using their JWT
    const clientSupabase = createClient(supabaseUrl, supabaseAnonKey, {
      global: { headers: { Authorization: authHeader } },
    })

    const {
      data: { user: callerUser },
      error: userError,
    } = await clientSupabase.auth.getUser()

    if (userError || !callerUser) {
      return new Response(JSON.stringify({ error: 'Invalid or expired session' }), {
        status: 401,
        headers: { ...corsHeaders, 'Content-Type': 'application/json' },
      })
    }

    // 2. Check if caller is active gym owner using service client
    const adminSupabase = createClient(supabaseUrl, supabaseServiceKey)

    const { data: callerProfile, error: profileCheckError } = await adminSupabase
      .from('profiles')
      .select('role, is_active')
      .eq('id', callerUser.id)
      .single()

    if (profileCheckError || callerProfile?.role !== 'owner' || !callerProfile?.is_active) {
      return new Response(JSON.stringify({ error: 'Forbidden: Only active gym owners can provision coaches' }), {
        status: 403,
        headers: { ...corsHeaders, 'Content-Type': 'application/json' },
      })
    }

    // 3. Parse and validate body
    const { email, password, full_name, phone, specialization, bio } = await req.json()

    if (!email || !password || !full_name) {
      return new Response(JSON.stringify({ error: 'Missing required fields: email, password, full_name' }), {
        status: 400,
        headers: { ...corsHeaders, 'Content-Type': 'application/json' },
      })
    }

    // 4. Create new user via admin auth API with trusted app_metadata
    const { data: newUser, error: createError } = await adminSupabase.auth.admin.createUser({
      email: email.trim().toLowerCase(),
      password,
      email_confirm: true,
      app_metadata: {
        role: 'trainer',
        provisioned_by: callerUser.id,
      },
      user_metadata: {
        full_name: full_name.trim(),
        role: 'trainer',
        phone: phone || null,
      },
    })

    if (createError || !newUser.user) {
      const isDuplicate = createError?.message?.toLowerCase().includes('already') ||
                          createError?.message?.toLowerCase().includes('registered') ||
                          (createError as any)?.status === 422
      return new Response(
        JSON.stringify({
          error: createError?.message || 'Failed to create user',
          code: isDuplicate ? 'DUPLICATE_EMAIL' : 'AUTH_CREATION_FAILED',
        }),
        {
          status: 400,
          headers: { ...corsHeaders, 'Content-Type': 'application/json' },
        }
      )
    }

    const trainerId = newUser.user.id

    try {
      // 5. Ensure profile is upserted with trainer role
      const { data: profile, error: upsertError } = await adminSupabase
        .from('profiles')
        .upsert({
          id: trainerId,
          email: email.trim().toLowerCase(),
          full_name: full_name.trim(),
          phone: phone || null,
          role: 'trainer',
          is_active: true,
          updated_at: new Date().toISOString(),
        })
        .select()
        .single()

      if (upsertError) {
        throw new Error(upsertError.message)
      }

      // 6. Insert trainer profile details if provided
      if (specialization || bio) {
        const { error: tpErr } = await adminSupabase.from('trainer_profiles').upsert({
          id: trainerId,
          specialization: specialization || null,
          bio: bio || null,
          updated_at: new Date().toISOString(),
        })
        if (tpErr) throw new Error(tpErr.message)
      }

      return new Response(JSON.stringify({ success: true, trainer: profile }), {
        status: 201,
        headers: { ...corsHeaders, 'Content-Type': 'application/json' },
      })
    } catch (cleanupErr: any) {
      console.error(`[create-coach] Database setup failed for ${trainerId}. Initiating compensating Auth deletion.`, cleanupErr)
      let compensationStatus: 'completed' | 'failed' = 'failed'
      let compensationError: string | null = null

      try {
        const { error: delError } = await adminSupabase.auth.admin.deleteUser(trainerId)
        if (delError) {
          compensationStatus = 'failed'
          compensationError = delError.message
        } else {
          compensationStatus = 'completed'
        }
      } catch (delEx: any) {
        compensationStatus = 'failed'
        compensationError = delEx?.message || 'Exception during Auth user deletion'
      }

      if (compensationStatus === 'failed') {
        console.error(
          `[CRITICAL_RECOVERY_REQUIRED] Failed to compensate orphaned Auth user ${trainerId} (${email}). ` +
            `Database error: ${cleanupErr.message}. Compensation error: ${compensationError}`
        )
        return new Response(
          JSON.stringify({
            error: `Database provisioning failed: ${cleanupErr.message}. Automated compensation failed to delete Auth user: ${compensationError}.`,
            critical_recovery_required: true,
            compensation_status: 'failed',
            orphaned_user_id: trainerId,
            email: email.trim().toLowerCase(),
            compensation_error: compensationError,
          }),
          {
            status: 500,
            headers: { ...corsHeaders, 'Content-Type': 'application/json' },
          }
        )
      }

      return new Response(
        JSON.stringify({
          error: `Database provisioning failed: ${cleanupErr.message}. Auth account was removed by compensating action.`,
          critical_recovery_required: false,
          compensation_status: 'completed',
          orphaned_auth_cleaned: true,
        }),
        {
          status: 500,
          headers: { ...corsHeaders, 'Content-Type': 'application/json' },
        }
      )
    }
  } catch (err: any) {
    return new Response(JSON.stringify({ error: err.message || 'Internal server error' }), {
      status: 500,
      headers: { ...corsHeaders, 'Content-Type': 'application/json' },
    })
  }
})

