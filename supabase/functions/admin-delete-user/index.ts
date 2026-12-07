// Supabase Edge Function: admin-delete-user
// Authoritative endpoint for Gym Owners to permanently delete Trainer and Trainee accounts.
// Enforces caller authentication, active gym owner verification, strict protection against deleting owners,
// storage bucket cleanup, relational integrity preservation, and GoTrue Auth account deletion.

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

interface DeleteUserRequest {
  target_user_id: string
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

    if (callerProfile.role !== 'owner' || !callerProfile.is_active) {
      return new Response(
        JSON.stringify({ error: 'Forbidden: Only active gym owners can delete user accounts.' }),
        {
          status: 403,
          headers: { ...corsHeaders, 'Content-Type': 'application/json' },
        }
      )
    }

    // 3. Parse and Validate Request Payload
    let body: DeleteUserRequest
    try {
      body = await req.json()
    } catch {
      return new Response(JSON.stringify({ error: 'Invalid JSON body' }), {
        status: 400,
        headers: { ...corsHeaders, 'Content-Type': 'application/json' },
      })
    }

    const targetUserId = body.target_user_id?.trim()
    if (!targetUserId) {
      return new Response(JSON.stringify({ error: 'target_user_id is required' }), {
        status: 400,
        headers: { ...corsHeaders, 'Content-Type': 'application/json' },
      })
    }

    // 4. Strict Self-Deletion and Owner Protection Guards
    if (targetUserId === callerUser.id) {
      return new Response(JSON.stringify({ error: 'Forbidden: Gym Owners cannot delete their own account.' }), {
        status: 403,
        headers: { ...corsHeaders, 'Content-Type': 'application/json' },
      })
    }

    const { data: targetProfile } = await adminSupabase
      .from('profiles')
      .select('id, email, role, avatar_url')
      .eq('id', targetUserId)
      .maybeSingle()

    if (targetProfile && targetProfile.role === 'owner') {
      return new Response(JSON.stringify({ error: 'Forbidden: Owner accounts can never be deleted.' }), {
        status: 403,
        headers: { ...corsHeaders, 'Content-Type': 'application/json' },
      })
    }

    // Check GoTrue auth user metadata as well
    const { data: targetAuthUser } = await adminSupabase.auth.admin.getUserById(targetUserId)
    const targetAuthRole =
      (targetAuthUser?.user?.app_metadata?.role as string) ||
      (targetAuthUser?.user?.user_metadata?.role as string)

    if (targetAuthRole === 'owner') {
      return new Response(JSON.stringify({ error: 'Forbidden: Owner accounts can never be deleted.' }), {
        status: 403,
        headers: { ...corsHeaders, 'Content-Type': 'application/json' },
      })
    }

    const targetRole = targetProfile?.role || targetAuthRole || 'trainee'

    // 5. STAGE 1: Storage Objects Cleanup
    // 5.1 Avatar cleanup
    try {
      const { data: avatarFiles } = await adminSupabase.storage.from('avatars').list('', {
        search: targetUserId,
      })
      if (avatarFiles && avatarFiles.length > 0) {
        const fileNames = avatarFiles.map((f) => f.name)
        await adminSupabase.storage.from('avatars').remove(fileNames)
      }
    } catch (e) {
      console.warn('[admin-delete-user] Avatar cleanup notice:', e)
    }

    // 5.2 Progress Photos cleanup (if trainee)
    if (targetRole === 'trainee') {
      try {
        const { data: photoFiles } = await adminSupabase.storage
          .from('progress-photos')
          .list(targetUserId, { limit: 100 })
        if (photoFiles && photoFiles.length > 0) {
          const filePaths = photoFiles.map((f) => `${targetUserId}/${f.name}`)
          await adminSupabase.storage.from('progress-photos').remove(filePaths)
        }
      } catch (e) {
        console.warn('[admin-delete-user] Progress photo cleanup notice:', e)
      }
    }

    // 6. STAGE 2: Relational Dependencies & Data Integrity Cleanup
    if (targetRole === 'trainer') {
      // 6.1 Preserving Gym Integrity for Trainer Deletion:
      // Reassign non-cascading foreign keys to the Gym Owner so trainees lose NO workout or diet plans!
      await adminSupabase
        .from('workout_plans')
        .update({ trainer_id: callerUser.id })
        .eq('trainer_id', targetUserId)

      await adminSupabase
        .from('diet_plans')
        .update({ trainer_id: callerUser.id })
        .eq('trainer_id', targetUserId)

      await adminSupabase
        .from('exercises')
        .update({ created_by: callerUser.id })
        .eq('created_by', targetUserId)

      await adminSupabase
        .from('foods')
        .update({ created_by: callerUser.id })
        .eq('created_by', targetUserId)

      await adminSupabase
        .from('subscriptions')
        .update({ created_by: callerUser.id })
        .eq('created_by', targetUserId)

      await adminSupabase
        .from('subscription_history')
        .update({ performed_by: callerUser.id })
        .eq('performed_by', targetUserId)

      await adminSupabase
        .from('trainer_assignments')
        .update({ assigned_by: callerUser.id })
        .eq('assigned_by', targetUserId)

      await adminSupabase
        .from('conversations')
        .update({ created_by: callerUser.id })
        .eq('created_by', targetUserId)

      // Remove trainer assignments where this trainer is assigned
      await adminSupabase
        .from('trainer_assignments')
        .delete()
        .eq('trainer_id', targetUserId)

      await adminSupabase
        .from('trainer_profiles')
        .delete()
        .eq('id', targetUserId)
    } else {
      // 6.2 Trainee Relational Cleanup
      // Cascade delete workout sessions & logs
      const { data: sessions } = await adminSupabase
        .from('workout_sessions')
        .select('id')
        .eq('trainee_id', targetUserId)

      if (sessions && sessions.length > 0) {
        const sessionIds = sessions.map((s) => s.id)
        const { data: exerciseLogs } = await adminSupabase
          .from('workout_exercise_logs')
          .select('id')
          .in('session_id', sessionIds)

        if (exerciseLogs && exerciseLogs.length > 0) {
          const exLogIds = exerciseLogs.map((e) => e.id)
          await adminSupabase.from('workout_set_logs').delete().in('exercise_log_id', exLogIds)
          await adminSupabase.from('workout_exercise_logs').delete().in('session_id', sessionIds)
        }
        await adminSupabase.from('workout_sessions').delete().eq('trainee_id', targetUserId)
      }

      // Cascade delete workout plans & days & exercises
      const { data: plans } = await adminSupabase
        .from('workout_plans')
        .select('id')
        .eq('trainee_id', targetUserId)

      if (plans && plans.length > 0) {
        const planIds = plans.map((p) => p.id)
        const { data: days } = await adminSupabase
          .from('workout_days')
          .select('id')
          .in('workout_plan_id', planIds)

        if (days && days.length > 0) {
          const dayIds = days.map((d) => d.id)
          await adminSupabase.from('workout_plan_exercises').delete().in('workout_day_id', dayIds)
          await adminSupabase.from('workout_days').delete().in('workout_plan_id', planIds)
        }
        await adminSupabase.from('workout_plans').delete().eq('trainee_id', targetUserId)
      }

      // Cascade delete diet plans & meals & items
      const { data: dietPlans } = await adminSupabase
        .from('diet_plans')
        .select('id')
        .eq('trainee_id', targetUserId)

      if (dietPlans && dietPlans.length > 0) {
        const dietPlanIds = dietPlans.map((dp) => dp.id)
        const { data: meals } = await adminSupabase
          .from('diet_plan_meals')
          .select('id')
          .in('diet_plan_id', dietPlanIds)

        if (meals && meals.length > 0) {
          const mealIds = meals.map((m) => m.id)
          await adminSupabase.from('diet_meal_items').delete().in('meal_id', mealIds)
          await adminSupabase.from('diet_plan_meals').delete().in('diet_plan_id', dietPlanIds)
        }
        await adminSupabase.from('diet_plans').delete().eq('trainee_id', targetUserId)
      }

      await adminSupabase.from('meal_logs').delete().eq('trainee_id', targetUserId)
      await adminSupabase.from('monthly_workout_summaries').delete().eq('trainee_id', targetUserId)
      await adminSupabase.from('monthly_nutrition_summaries').delete().eq('trainee_id', targetUserId)
      await adminSupabase.from('progress_photos').delete().eq('trainee_id', targetUserId)

      // Subscriptions & history
      const { data: subs } = await adminSupabase
        .from('subscriptions')
        .select('id')
        .eq('trainee_id', targetUserId)

      if (subs && subs.length > 0) {
        const subIds = subs.map((s) => s.id)
        await adminSupabase.from('subscription_history').delete().in('subscription_id', subIds)
        await adminSupabase.from('subscriptions').delete().eq('trainee_id', targetUserId)
      }

      await adminSupabase.from('trainer_assignments').delete().eq('trainee_id', targetUserId)
      await adminSupabase.from('trainee_profiles').delete().eq('id', targetUserId)
    }

    // 6.3 Shared Records Cleanup
    // Delete messages sent by the target user
    await adminSupabase.from('messages').delete().eq('sender_id', targetUserId)

    // Remove user from conversation memberships
    await adminSupabase.from('conversation_members').delete().eq('user_id', targetUserId)

    // Delete notifications, device tokens, preferences, audit records
    await adminSupabase.from('notifications').delete().eq('user_id', targetUserId)
    await adminSupabase.from('device_tokens').delete().eq('user_id', targetUserId)
    await adminSupabase.from('user_preferences').delete().eq('id', targetUserId)
    await adminSupabase.from('account_status_audit_log').delete().eq('profile_id', targetUserId)

    // Delete public.profiles record
    await adminSupabase.from('profiles').delete().eq('id', targetUserId)

    // 7. STAGE 3: Delete GoTrue Auth Account via Admin API
    const { error: authDeleteError } = await adminSupabase.auth.admin.deleteUser(targetUserId)
    if (authDeleteError) {
      console.error('[admin-delete-user] Auth deletion error:', authDeleteError)
      // Even if GoTrue returned an error (e.g. user already absent), check if user is gone
      const { data: checkUser } = await adminSupabase.auth.admin.getUserById(targetUserId)
      if (checkUser?.user) {
        return new Response(
          JSON.stringify({
            error: `Database cleaned up, but Auth user deletion failed: ${authDeleteError.message}`,
            stage: 'auth_deletion',
            partial: true,
          }),
          {
            status: 500,
            headers: { ...corsHeaders, 'Content-Type': 'application/json' },
          }
        )
      }
    }

    // 8. Success Response
    return new Response(
      JSON.stringify({
        success: true,
        message: 'User permanently deleted from GymGenie',
        target_user_id: targetUserId,
      }),
      {
        status: 200,
        headers: { ...corsHeaders, 'Content-Type': 'application/json' },
      }
    )
  } catch (err: any) {
    console.error('[admin-delete-user] Unexpected error:', err)
    return new Response(
      JSON.stringify({ error: err?.message || 'An unexpected server error occurred' }),
      {
        status: 500,
        headers: { ...corsHeaders, 'Content-Type': 'application/json' },
      }
    )
  }
})

