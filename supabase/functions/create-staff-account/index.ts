// Supabase Edge Function: create-staff-account
// Secure, server-authoritative endpoint for Gym Owners to provision new staff (trainer) accounts.
// Enforces caller authentication, active gym owner verification, role constraint enforcement,
// atomic sub-profile initialization, and automated cleanup of orphaned Auth users on failure.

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

interface CreateStaffRequest {
  email: string
  password: string
  full_name: string
  role?: string
  phone?: string | null
  specialization?: string | null
  bio?: string | null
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

    // Caller client verifies caller JWT against GoTrue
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

    // 2. Server-Authoritative Owner Verification
    const adminSupabase = createClient(supabaseUrl, supabaseServiceKey)

    const { data: callerProfile, error: profileCheckError } = await adminSupabase
      .from('profiles')
      .select('role, is_active')
      .eq('id', callerUser.id)
      .single()

    if (profileCheckError || !callerProfile) {
      return new Response(JSON.stringify({ error: 'Caller profile could not be verified' }), {
        status: 403,
        headers: { ...corsHeaders, 'Content-Type': 'application/json' },
      })
    }

    if (callerProfile.role !== 'owner' || !callerProfile.is_active) {
      return new Response(
        JSON.stringify({ error: 'Forbidden: Only active gym owners can provision staff accounts' }),
        {
          status: 403,
          headers: { ...corsHeaders, 'Content-Type': 'application/json' },
        }
      )
    }

    // 3. Parse and strictly validate input
    const body: CreateStaffRequest = await req.json()
    const { email, password, full_name, phone, specialization, bio } = body
    const requestedRole = body.role || 'trainer'

    if (!email || typeof email !== 'string' || !email.includes('@')) {
      return new Response(JSON.stringify({ error: 'A valid email address is required' }), {
        status: 400,
        headers: { ...corsHeaders, 'Content-Type': 'application/json' },
      })
    }

    if (!password || typeof password !== 'string' || password.length < 8) {
      return new Response(
        JSON.stringify({ error: 'Password must be a string containing at least 8 characters' }),
        {
          status: 400,
          headers: { ...corsHeaders, 'Content-Type': 'application/json' },
        }
      )
    }

    if (!full_name || typeof full_name !== 'string' || full_name.trim().length === 0) {
      return new Response(JSON.stringify({ error: 'Full name is required' }), {
        status: 400,
        headers: { ...corsHeaders, 'Content-Type': 'application/json' },
      })
    }

    // Strict role check: This endpoint ONLY provisions 'trainer' staff accounts
    if (requestedRole !== 'trainer') {
      return new Response(
        JSON.stringify({ error: 'Invalid staff role: only "trainer" accounts can be created via this endpoint' }),
        {
          status: 400,
          headers: { ...corsHeaders, 'Content-Type': 'application/json' },
        }
      )
    }

    // 4. Create new Auth user with trusted app_metadata and email confirmation disabled
    // Setting email_confirm: true ensures GoTrue marks the user as confirmed immediately,
    // populates email_confirmed_at, does NOT send an email confirmation link or OTP,
    // and allows the trainer to sign in immediately using their email and password.
    const { data: authResult, error: createError } = await adminSupabase.auth.admin.createUser({
      email: email.trim().toLowerCase(),
      password,
      email_confirm: true,
      app_metadata: {
        role: 'trainer',
        provisioned_by: callerUser.id,
        provisioned_at: new Date().toISOString(),
      },
      user_metadata: {
        full_name: full_name.trim(),
        role: 'trainer',
        phone: phone ? phone.trim() : null,
      },
    })

    let staffId: string
    let isExistingAccount = false

    if (createError || !authResult.user) {
      const isDuplicate =
        createError?.message?.toLowerCase().includes('already') ||
        createError?.message?.toLowerCase().includes('registered') ||
        (createError as any)?.status === 422

      if (isDuplicate) {
        // Safe Recovery Path for Existing Partial Trainer Account
        // The previously created Trainer account must NOT be duplicated, deleted, or recreated.
        // We find the existing Auth user, verify they are not an Owner, confirm their email,
        // and complete profile provisioning safely.
        const normalizedEmail = email.trim().toLowerCase()
        const { data: listData, error: listError } = await adminSupabase.auth.admin.listUsers()

        const existingAuthUser = listData?.users?.find(
          (u) => u.email?.trim().toLowerCase() === normalizedEmail
        )

        if (existingAuthUser) {
          // Escalation Defense: Guard against modifying an Owner account
          const { data: existingProfile } = await adminSupabase
            .from('profiles')
            .select('id, role, is_active')
            .eq('id', existingAuthUser.id)
            .maybeSingle()

          if (existingProfile?.role === 'owner' || existingAuthUser.app_metadata?.role === 'owner') {
            return new Response(
              JSON.stringify({
                error: 'Forbidden: An account with this email is already a Gym Owner and cannot be modified via staff provisioning',
                code: 'OWNER_CONFLICT',
              }),
              { status: 403, headers: { ...corsHeaders, 'Content-Type': 'application/json' } }
            )
          }

          // Role Boundary Defense: Guard against converting an existing Trainee account to a Trainer
          if (
            existingProfile?.role === 'trainee' ||
            existingAuthUser.app_metadata?.role === 'trainee' ||
            existingAuthUser.user_metadata?.role === 'trainee'
          ) {
            return new Response(
              JSON.stringify({
                error: 'Forbidden: An account with this email is already registered as a Trainee and cannot be converted to a Trainer',
                code: 'ROLE_CONFLICT',
              }),
              { status: 409, headers: { ...corsHeaders, 'Content-Type': 'application/json' } }
            )
          }

          // Guard against overwriting an already complete and active Trainer account
          if (existingProfile && existingProfile.role === 'trainer') {
            const { data: existingTrainerProfile } = await adminSupabase
              .from('trainer_profiles')
              .select('id')
              .eq('id', existingAuthUser.id)
              .maybeSingle()

            if (existingTrainerProfile && existingAuthUser.email_confirmed_at) {
              return new Response(
                JSON.stringify({
                  error: 'A trainer with this email address is already registered.',
                  code: 'DUPLICATE_EMAIL',
                }),
                { status: 400, headers: { ...corsHeaders, 'Content-Type': 'application/json' } }
              )
            }
          }

          // Inspect Auth confirmation status and update password & confirmation immediately
          // Setting email_confirm: true ensures unconfirmed partial accounts become confirmed
          // without sending any confirmation emails or OTPs, allowing immediate sign-in.
          const { error: updateAuthError } = await adminSupabase.auth.admin.updateUserById(
            existingAuthUser.id,
            {
              password,
              email_confirm: true,
              app_metadata: {
                ...existingAuthUser.app_metadata,
                role: 'trainer',
                provisioned_by: callerUser.id,
                recovered_at: new Date().toISOString(),
              },
              user_metadata: {
                ...existingAuthUser.user_metadata,
                full_name: full_name.trim(),
                role: 'trainer',
                phone: phone ? phone.trim() : null,
              },
            }
          )

          if (updateAuthError) {
            return new Response(
              JSON.stringify({
                error: `Failed to update existing trainer authentication: ${updateAuthError.message}`,
                code: 'AUTH_UPDATE_FAILED',
              }),
              { status: 500, headers: { ...corsHeaders, 'Content-Type': 'application/json' } }
            )
          }

          staffId = existingAuthUser.id
          isExistingAccount = true
        } else {
          return new Response(
            JSON.stringify({
              error: createError?.message || 'A user with this email is already registered.',
              code: 'DUPLICATE_EMAIL',
            }),
            { status: 400, headers: { ...corsHeaders, 'Content-Type': 'application/json' } }
          )
        }
      } else {
        return new Response(
          JSON.stringify({
            error: createError?.message || 'Failed to create staff authentication',
            code: 'AUTH_CREATION_FAILED',
          }),
          { status: 400, headers: { ...corsHeaders, 'Content-Type': 'application/json' } }
        )
      }
    } else {
      staffId = authResult.user.id
    }

    // 5. Ensure profile is updated/confirmed with trainer attributes
    try {
      const { data: profile, error: profileUpdateError } = await adminSupabase
        .from('profiles')
        .upsert({
          id: staffId,
          email: email.trim().toLowerCase(),
          full_name: full_name.trim(),
          phone: phone ? phone.trim() : null,
          role: 'trainer',
          is_active: true,
          updated_at: new Date().toISOString(),
        })
        .select()
        .single()

      if (profileUpdateError) {
        throw new Error(`Profile initialization failed: ${profileUpdateError.message}`)
      }

      // 6. Upsert trainer_profiles specialization and bio if provided
      if (specialization || bio) {
        const { error: trainerProfileError } = await adminSupabase
          .from('trainer_profiles')
          .upsert({
            id: staffId,
            specialization: specialization ? specialization.trim() : null,
            bio: bio ? bio.trim() : null,
            updated_at: new Date().toISOString(),
          })

        if (trainerProfileError) {
          throw new Error(`Trainer profile metadata initialization failed: ${trainerProfileError.message}`)
        }
      }

      return new Response(
        JSON.stringify({
          success: true,
          trainer: profile,
          recovered: isExistingAccount,
          message: isExistingAccount
            ? 'Existing partial trainer account recovered, email confirmed, and profile provisioned successfully'
            : 'Trainer account provisioned successfully',
        }),
        {
          status: isExistingAccount ? 200 : 201,
          headers: { ...corsHeaders, 'Content-Type': 'application/json' },
        }
      )
    } catch (cleanupErr: any) {
      if (isExistingAccount) {
        console.error(
          `[StaffProvisioning] Failure during profile setup for existing Auth user ${staffId}:`,
          cleanupErr
        )
        return new Response(
          JSON.stringify({
            error: `Database provisioning failed for existing trainer: ${cleanupErr.message}`,
            code: 'PROFILE_PROVISIONING_FAILED',
          }),
          { status: 500, headers: { ...corsHeaders, 'Content-Type': 'application/json' } }
        )
      }

      // 7. Compensating Action: Attempt deletion of orphaned newly created Auth user
      console.error(
        `[StaffProvisioning] Failure during profile setup for Auth user ${staffId}. Initiating compensating Auth deletion.`,
        cleanupErr
      )

      let compensationStatus: 'completed' | 'failed' = 'failed'
      let compensationError: string | null = null

      try {
        const { error: deleteError } = await adminSupabase.auth.admin.deleteUser(staffId)
        if (deleteError) {
          compensationStatus = 'failed'
          compensationError = deleteError.message
        } else {
          compensationStatus = 'completed'
        }
      } catch (delEx: any) {
        compensationStatus = 'failed'
        compensationError = delEx?.message || 'Exception during Auth user deletion'
      }

      if (compensationStatus === 'failed') {
        console.error(
          `[CRITICAL_RECOVERY_REQUIRED] Failed to compensate orphaned Auth user ${staffId} (${email}). ` +
          `Database error: ${cleanupErr.message}. Compensation error: ${compensationError}`
        )
        return new Response(
          JSON.stringify({
            error: `Database provisioning failed: ${cleanupErr.message}. Automated compensation failed to delete Auth user: ${compensationError}.`,
            critical_recovery_required: true,
            compensation_status: 'failed',
            orphaned_user_id: staffId,
            email: email.trim().toLowerCase(),
            compensation_error: compensationError,
          }),
          {
            status: 500,
            headers: { ...corsHeaders, 'Content-Type': 'application/json' },
          }
        )
      }

      console.info(`[StaffProvisioning] Successfully executed compensating deletion for orphaned Auth user ${staffId}.`)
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
    console.error('[StaffProvisioning] Unhandled exception:', err)
    return new Response(JSON.stringify({ error: err.message || 'Internal server error' }), {
      status: 500,
      headers: { ...corsHeaders, 'Content-Type': 'application/json' },
    })
  }
})

