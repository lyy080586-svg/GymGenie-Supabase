// Supabase Edge Function: admin-reset-password
// Administrative password reset endpoint for Gym Owners.
// Supports:
// 1. Method A: Dispatching a password recovery link to the user's email.
// 2. Method B: Setting a secure temporary password with mandatory first-login password change.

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

interface ResetPasswordRequest {
  target_user_id?: string
  action: 'send_reset_link' | 'set_temporary_password' | 'complete_mandatory_password_change'
  custom_password?: string
  new_password?: string
  redirect_url?: string
}

function generateSecureTemporaryPassword(length = 16): string {
  const upper = 'ABCDEFGHJKLMNPQRSTUVWXYZ'
  const lower = 'abcdefghijkmnopqrstuvwxyz'
  const numbers = '23456789'
  const symbols = '!@#$%^&*()-_=+'
  const allChars = upper + lower + numbers + symbols

  const array = new Uint8Array(length)
  crypto.getRandomValues(array)

  // Guarantee at least one of each character category
  const chars = [
    upper[array[0] % upper.length],
    lower[array[1] % lower.length],
    numbers[array[2] % numbers.length],
    symbols[array[3] % symbols.length],
  ]

  for (let i = 4; i < length; i++) {
    chars.push(allChars[array[i] % allChars.length])
  }

  // Shuffle using Fisher-Yates
  for (let i = chars.length - 1; i > 0; i--) {
    const j = array[i] % (i + 1)
    const temp = chars[i]
    chars[i] = chars[j]
    chars[j] = temp
  }

  return chars.join('')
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

    // 2. Authorize Caller: Must be an Active Gym Owner
    const adminSupabase = createClient(supabaseUrl, supabaseServiceKey)

    const { data: callerProfile, error: profileCheckError } = await adminSupabase
      .from('profiles')
      .select('role, is_active')
      .eq('id', callerUser.id)
      .maybeSingle()

    if (profileCheckError || !callerProfile) {
      return new Response(JSON.stringify({ error: 'Caller profile not found' }), {
        status: 403,
        headers: { ...corsHeaders, 'Content-Type': 'application/json' },
      })
    }

    // 2. Parse Request
    let body: ResetPasswordRequest
    try {
      body = await req.json()
    } catch {
      return new Response(JSON.stringify({ error: 'Invalid JSON body' }), {
        status: 400,
        headers: { ...corsHeaders, 'Content-Type': 'application/json' },
      })
    }

    const action = body.action

    // Self-Service: Complete Mandatory Password Change (any authenticated user under mandatory change)
    if (action === 'complete_mandatory_password_change') {
      const newPassword = (body.new_password || body.custom_password)?.trim()
      if (!newPassword || newPassword.length < 6) {
        return new Response(
          JSON.stringify({ error: 'Password must be at least 6 characters long' }),
          { status: 400, headers: { ...corsHeaders, 'Content-Type': 'application/json' } }
        )
      }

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
          { status: 500, headers: { ...corsHeaders, 'Content-Type': 'application/json' } }
        )
      }

      return new Response(
        JSON.stringify({
          success: true,
          method: 'complete_mandatory_password_change',
          must_change_password: false,
          message: 'Password updated successfully and mandatory change requirement cleared.',
        }),
        { status: 200, headers: { ...corsHeaders, 'Content-Type': 'application/json' } }
      )
    }

    // 3. Authorize Owner for Administrative Actions
    if (callerProfile.role !== 'owner' || !callerProfile.is_active) {
      return new Response(
        JSON.stringify({ error: 'Forbidden: Only active gym owners can reset user passwords.' }),
        {
          status: 403,
          headers: { ...corsHeaders, 'Content-Type': 'application/json' },
        }
      )
    }

    const targetUserId = body.target_user_id?.trim()
    if (!targetUserId || !action) {
      return new Response(
        JSON.stringify({ error: 'target_user_id and action are required' }),
        {
          status: 400,
          headers: { ...corsHeaders, 'Content-Type': 'application/json' },
        }
      )
    }

    // 4. Target Guards: Prevent modifying Owner passwords or self
    if (targetUserId === callerUser.id) {
      return new Response(
        JSON.stringify({
          error: 'Forbidden: Gym Owners must change their own password via Settings -> Security.',
        }),
        {
          status: 403,
          headers: { ...corsHeaders, 'Content-Type': 'application/json' },
        }
      )
    }

    const { data: targetProfile } = await adminSupabase
      .from('profiles')
      .select('id, email, role')
      .eq('id', targetUserId)
      .maybeSingle()

    if (targetProfile && targetProfile.role === 'owner') {
      return new Response(
        JSON.stringify({ error: 'Forbidden: Cannot reset the password of a Gym Owner.' }),
        {
          status: 403,
          headers: { ...corsHeaders, 'Content-Type': 'application/json' },
        }
      )
    }

    const { data: targetAuthUser, error: authUserError } =
      await adminSupabase.auth.admin.getUserById(targetUserId)

    if (authUserError || !targetAuthUser?.user) {
      return new Response(JSON.stringify({ error: 'Target user account not found' }), {
        status: 404,
        headers: { ...corsHeaders, 'Content-Type': 'application/json' },
      })
    }

    const targetUser = targetAuthUser.user
    const targetEmail = targetUser.email
    if (!targetEmail) {
      return new Response(JSON.stringify({ error: 'Target user has no email address' }), {
        status: 400,
        headers: { ...corsHeaders, 'Content-Type': 'application/json' },
      })
    }

    const targetAuthRole =
      (targetUser.app_metadata?.role as string) ||
      (targetUser.user_metadata?.role as string)

    if (targetAuthRole === 'owner') {
      return new Response(
        JSON.stringify({ error: 'Forbidden: Cannot reset the password of a Gym Owner.' }),
        {
          status: 403,
          headers: { ...corsHeaders, 'Content-Type': 'application/json' },
        }
      )
    }

    // 5. Method Execution
    if (action === 'send_reset_link') {
      // Method A: Send Password Reset Link
      const redirectUrl = body.redirect_url || undefined

      // Attempt to generate recovery link or send email
      try {
        const { error: resetError } = await adminSupabase.auth.resetPasswordForEmail(
          targetEmail,
          { redirectTo: redirectUrl }
        )

        if (resetError) {
          // Check for rate limit
          const isRateLimit =
            (resetError as any).status === 429 ||
            resetError.message.toLowerCase().includes('rate limit')

          if (isRateLimit) {
            return new Response(
              JSON.stringify({
                error:
                  'Email delivery rate limit reached for Supabase default SMTP. Please try again later or use the temporary password option.',
                rate_limited: true,
              }),
              {
                status: 429,
                headers: { ...corsHeaders, 'Content-Type': 'application/json' },
              }
            )
          }

          return new Response(JSON.stringify({ error: resetError.message }), {
            status: 400,
            headers: { ...corsHeaders, 'Content-Type': 'application/json' },
          })
        }

        return new Response(
          JSON.stringify({
            success: true,
            method: 'send_reset_link',
            message: `Password reset link dispatched to ${targetEmail}`,
          }),
          {
            status: 200,
            headers: { ...corsHeaders, 'Content-Type': 'application/json' },
          }
        )
      } catch (err: any) {
        return new Response(JSON.stringify({ error: err?.message || 'Failed to dispatch reset email' }), {
          status: 500,
          headers: { ...corsHeaders, 'Content-Type': 'application/json' },
        })
      }
    } else if (action === 'set_temporary_password') {
      // Method B: Set Temporary Password with Mandatory First-Login Password Change
      const tempPassword = body.custom_password?.trim() || generateSecureTemporaryPassword(16)

      if (tempPassword.length < 6) {
        return new Response(
          JSON.stringify({ error: 'Temporary password must be at least 6 characters' }),
          {
            status: 400,
            headers: { ...corsHeaders, 'Content-Type': 'application/json' },
          }
        )
      }

      const existingUserMeta = targetUser.user_metadata || {}
      const existingAppMeta = targetUser.app_metadata || {}

      const { error: updateError } = await adminSupabase.auth.admin.updateUserById(
        targetUserId,
        {
          password: tempPassword,
          user_metadata: {
            ...existingUserMeta,
            must_change_password: true,
            temporary_password_set_at: new Date().toISOString(),
            temporary_password_set_by: callerUser.id,
          },
          app_metadata: {
            ...existingAppMeta,
            must_change_password: true,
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

      return new Response(
        JSON.stringify({
          success: true,
          method: 'set_temporary_password',
          temporary_password: tempPassword,
          must_change_password: true,
          message: 'Temporary password assigned. User will be forced to change it on next login.',
        }),
        {
          status: 200,
          headers: { ...corsHeaders, 'Content-Type': 'application/json' },
        }
      )
    } else {
      return new Response(JSON.stringify({ error: `Unsupported action: ${action}` }), {
        status: 400,
        headers: { ...corsHeaders, 'Content-Type': 'application/json' },
      })
    }
  } catch (err: any) {
    console.error('[admin-reset-password] Unexpected error:', err)
    return new Response(
      JSON.stringify({ error: err?.message || 'An unexpected server error occurred' }),
      {
        status: 500,
        headers: { ...corsHeaders, 'Content-Type': 'application/json' },
      }
    )
  }
})

