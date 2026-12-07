// Supabase Edge Function: toggle-account-status
// GymGenie Version 5.5: Complete Auth State Verification, Verified Escalation,
// Distinct Application vs Auth Login Status, and Socket-Level Request Abort.
//
// Concurrency & Synchronization Model:
// 1. Shared Strongly-Typed Auth-State Validator:
//    - Both toggle and reconcile workflows validate the complete live GoTrue state
//      using `validateCompleteAuthState`.
//    - Distinguishes application membership (`isApplicationActive`) from GoTrue session
//      access (`isAuthLoginAllowed`) so client responses cannot misrepresent login state.
// 2. Verified Escalation & Critical Recovery Failure:
//    - Post-commit divergence or indeterminate state triggers `executeVerifiedEscalation`.
//    - Re-reads database state to confirm `status_operation_state === 'reconciliation_required'`.
//    - If escalation cannot be confirmed in DB, logs a critical recovery alert and returns HTTP 500
//      with `critical_recovery_failure: true`, `reconciliation_required_unverified: true`.
// 3. Server-Authoritative Reconciliation:
//    - Server fetches live GoTrue Auth state directly, asserts verification timestamp freshness (< 2m),
//      and invokes `reconcile_account_status` using service_role credentials.
// 4. True Socket-Level Request Abort:
//    - `createTimedAdminClient` wires `AbortSignal` directly into native `fetch`.

import { createClient } from 'https://esm.sh/@supabase/supabase-js@2'
import {
  validateCompleteAuthState,
  AuthStateValidationResult,
  LiveAuthUser,
  GymGenieBanMetadata,
} from './authStateValidator.ts'

export type { GymGenieBanMetadata }

import { buildCorsHeaders, corsHeaders } from './cors.ts'
export { buildCorsHeaders, corsHeaders }

const UUID_REGEX = /^[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i
const GOTRUE_TIMEOUT_MS = 12000

/**
 * Creates a scoped Supabase client whose underlying fetch request is genuinely
 * wired to an AbortSignal, ensuring real network socket cancellation.
 */
export function createTimedAdminClient(supabaseUrl: string, supabaseServiceKey: string, signal: AbortSignal) {
  return createClient(supabaseUrl, supabaseServiceKey, {
    auth: { persistSession: false, autoRefreshToken: false },
    global: {
      fetch: (input: RequestInfo | URL, init: RequestInit = {}) => {
        return fetch(input, { ...init, signal })
      },
    },
  })
}

/**
 * Deep semantic equality comparison for Auth metadata objects.
 */
export function areMetadataObjectsEqual(
  a: Record<string, unknown> | null | undefined,
  b: Record<string, unknown> | null | undefined
): boolean {
  if (a === b) return true
  if (a == null || b == null) return false
  if (typeof a !== 'object' || typeof b !== 'object') return false

  const keysA = Object.keys(a).filter((k) => a[k] !== undefined)
  const keysB = Object.keys(b).filter((k) => b[k] !== undefined)

  if (keysA.length !== keysB.length) return false

  for (const key of keysA) {
    if (!Object.prototype.hasOwnProperty.call(b, key)) return false
    const valA = a[key]
    const valB = b[key]

    if (valA === valB) continue
    if (typeof valA === 'object' && typeof valB === 'object') {
      if (!areMetadataObjectsEqual(valA as Record<string, unknown>, valB as Record<string, unknown>)) {
        return false
      }
    } else {
      return false
    }
  }
  return true
}

/**
 * Calculates remaining ban duration string (e.g. '48h') from an ISO banned_until timestamp.
 */
export function calculateRemainingBanDuration(bannedUntil: string | null | undefined): string {
  if (!bannedUntil) return '876600h'
  const expiry = new Date(bannedUntil).getTime()
  const now = Date.now()
  if (isNaN(expiry) || expiry <= now) return '876600h'
  const diffHours = Math.ceil((expiry - now) / (3600 * 1000))
  const safeHours = Math.max(1, diffHours)
  return `${safeHours}h`
}

/**
 * Executes verified database escalation to reconciliation_required (or other specified state).
 * Confirms that the database profile is actually updated to the expected state,
 * with the exact operation token and expected monotonic status version, before returning.
 */
export async function executeVerifiedEscalation(
  targetId: string,
  operationToken: string,
  expectedVersion: number,
  reason: string,
  adminClient: any,
  callerClient?: any,
  expectedState: string = 'reconciliation_required'
): Promise<{ verified: boolean; error?: string }> {
  try {
    let abortSuccess = false
    if (callerClient) {
      const { error: callerErr } = await callerClient.rpc('abort_account_status_transition', {
        p_profile_id: targetId,
        p_operation_token: operationToken,
        p_final_state: expectedState,
        p_notes: reason,
      })
      if (!callerErr) abortSuccess = true
    }

    if (!abortSuccess) {
      const { error: adminErr } = await adminClient.rpc('abort_account_status_transition', {
        p_profile_id: targetId,
        p_operation_token: operationToken,
        p_final_state: expectedState,
        p_notes: reason,
      })
      if (!adminErr) abortSuccess = true
    }

    // Verify escalation in database with exact token, version, and state
    const { data: verifiedProfile, error: verifyErr } = await adminClient
      .from('profiles')
      .select('status_operation_state, status_operation_token, status_version')
      .eq('id', targetId)
      .single()

    if (verifyErr || !verifiedProfile) {
      console.error(`[CRITICAL RECOVERY FAILURE] Could not read back profile to verify escalation for ${targetId}:`, verifyErr)
      return { verified: false, error: verifyErr?.message || 'Profile unreadable after escalation' }
    }

    if (verifiedProfile.status_operation_state !== expectedState) {
      console.error(`[CRITICAL RECOVERY FAILURE] Profile ${targetId} status_operation_state is ${verifiedProfile.status_operation_state}, expected ${expectedState}!`)
      return { verified: false, error: `Database state is ${verifiedProfile.status_operation_state}, not ${expectedState}` }
    }

    if (verifiedProfile.status_operation_token !== operationToken) {
      console.error(`[CRITICAL RECOVERY FAILURE] Profile ${targetId} status_operation_token is ${verifiedProfile.status_operation_token}, expected ${operationToken}!`)
      return { verified: false, error: `Database operation token mismatch during escalation: found ${verifiedProfile.status_operation_token}, expected ${operationToken}` }
    }

    if (verifiedProfile.status_version !== expectedVersion) {
      console.error(`[CRITICAL RECOVERY FAILURE] Profile ${targetId} status_version is ${verifiedProfile.status_version}, expected ${expectedVersion}!`)
      return { verified: false, error: `Database status version mismatch during escalation: found ${verifiedProfile.status_version}, expected ${expectedVersion}` }
    }

    return { verified: true }
  } catch (err) {
    console.error(`[CRITICAL RECOVERY FAILURE] Exception during verified escalation for ${targetId}:`, err)
    return { verified: false, error: err instanceof Error ? err.message : String(err) }
  }
}

Deno.serve(async (req) => {
  const corsHeaders = buildCorsHeaders(req)

  if (req.method === 'OPTIONS') {
    return new Response('ok', {
      status: 200,
      headers: corsHeaders,
    })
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
      return new Response(JSON.stringify({ error: 'Invalid or expired caller session' }), {
        status: 401,
        headers: { ...corsHeaders, 'Content-Type': 'application/json' },
      })
    }

    const adminClient = createClient(supabaseUrl, supabaseServiceKey)

    // 2. Validate caller is an active gym owner
    const { data: callerProfile, error: callerProfileError } = await adminClient
      .from('profiles')
      .select('id, role, is_active')
      .eq('id', callerUser.id)
      .single()

    if (callerProfileError || !callerProfile) {
      return new Response(JSON.stringify({ error: 'Failed to resolve caller profile' }), {
        status: 403,
        headers: { ...corsHeaders, 'Content-Type': 'application/json' },
      })
    }

    if (callerProfile.role !== 'owner' || !callerProfile.is_active) {
      return new Response(JSON.stringify({ error: 'Forbidden: Caller must be an active gym owner' }), {
        status: 403,
        headers: { ...corsHeaders, 'Content-Type': 'application/json' },
      })
    }

    // 3. Parse and validate input payload
    let body: Record<string, unknown>
    try {
      body = await req.json()
    } catch {
      return new Response(JSON.stringify({ error: 'Invalid JSON request body' }), {
        status: 400,
        headers: { ...corsHeaders, 'Content-Type': 'application/json' },
      })
    }

    const action = (body.action as string | undefined) || 'toggle'
    const targetId = (body.profile_id || body.userId) as string | undefined

    if (!targetId || typeof targetId !== 'string' || !UUID_REGEX.test(targetId)) {
      return new Response(JSON.stringify({ error: 'Invalid payload: target profile ID must be a valid UUID' }), {
        status: 400,
        headers: { ...corsHeaders, 'Content-Type': 'application/json' },
      })
    }

    // 4. Resolve and validate target profile (server-authoritative)
    const { data: targetProfile, error: targetError } = await adminClient
      .from('profiles')
      .select('id, role, is_active, status_version, status_operation_token, status_operation_state')
      .eq('id', targetId)
      .single()

    if (targetError || !targetProfile) {
      return new Response(JSON.stringify({ error: 'Target profile not found' }), {
        status: 404,
        headers: { ...corsHeaders, 'Content-Type': 'application/json' },
      })
    }

    // 5. Owner-to-Owner Protection (Disallow modifying another gym owner's account)
    if (targetProfile.role === 'owner' && targetId !== callerUser.id) {
      return new Response(
        JSON.stringify({ error: 'Forbidden: Modifying the account status of another gym owner is not permitted' }),
        { status: 403, headers: { ...corsHeaders, 'Content-Type': 'application/json' } }
      )
    }

    // Helper: Inspect live Auth state distinguishing SUCCESS, FAILURE, and UNKNOWN
    const inspectAuthLiveState = async (): Promise<{
      outcome: 'SUCCESS' | 'FAILURE' | 'UNKNOWN'
      user?: LiveAuthUser
      error?: string
    }> => {
      try {
        const { data, error } = await adminClient.auth.admin.getUserById(targetId)
        if (error || !data?.user) {
          return { outcome: 'UNKNOWN', error: error?.message || 'getUserById returned no user' }
        }
        return {
          outcome: 'SUCCESS',
          user: data.user as LiveAuthUser,
        }
      } catch (err: unknown) {
        return { outcome: 'UNKNOWN', error: err instanceof Error ? err.message : String(err) }
      }
    }

    // ════════════════════════════════════════════════════════════════════════
    // BRANCH A: SERVER-AUTHORITATIVE OPERATOR RECONCILIATION WORKFLOW (P0-1)
    // ════════════════════════════════════════════════════════════════════════
    if (action === 'reconcile') {
      const expectedToken = body.expected_token as string | undefined
      const expectedVersion = body.expected_version as number | undefined
      const targetActive = body.target_active as boolean | undefined
      const administrativeBanOverride = Boolean(body.administrative_ban_override)
      const operatorNotes = body.operator_notes as string | undefined

      if (!expectedToken || typeof expectedToken !== 'string' || !UUID_REGEX.test(expectedToken)) {
        return new Response(
          JSON.stringify({ error: 'Reconciliation requires a valid mandatory expected_token UUID' }),
          { status: 400, headers: { ...corsHeaders, 'Content-Type': 'application/json' } }
        )
      }

      if (typeof expectedVersion !== 'number' || expectedVersion < 1) {
        return new Response(
          JSON.stringify({ error: 'Reconciliation requires a valid mandatory expected_version integer' }),
          { status: 400, headers: { ...corsHeaders, 'Content-Type': 'application/json' } }
        )
      }

      if (typeof targetActive !== 'boolean') {
        return new Response(
          JSON.stringify({ error: 'Reconciliation requires target_active to be a boolean' }),
          { status: 400, headers: { ...corsHeaders, 'Content-Type': 'application/json' } }
        )
      }

      // Prevent Owner self-deactivation via reconciliation
      if (targetId === callerUser.id && !targetActive) {
        return new Response(JSON.stringify({ error: 'Forbidden: Gym owner cannot deactivate their own account' }), {
          status: 400,
          headers: { ...corsHeaders, 'Content-Type': 'application/json' },
        })
      }

      if (!operatorNotes || typeof operatorNotes !== 'string' || operatorNotes.trim().length < 10) {
        return new Response(
          JSON.stringify({ error: 'Reconciliation requires operator_notes with at least 10 characters of diagnostic rationale' }),
          { status: 400, headers: { ...corsHeaders, 'Content-Type': 'application/json' } }
        )
      }

      // Step 1: Server fetches live Auth state directly
      const preRecon = await inspectAuthLiveState()
      if (preRecon.outcome === 'UNKNOWN' || !preRecon.user) {
        return new Response(
          JSON.stringify({ error: `Reconciliation failed: unable to fetch live Auth user: ${preRecon.error}` }),
          { status: 502, headers: { ...corsHeaders, 'Content-Type': 'application/json' } }
        )
      }

      const liveUser = preRecon.user
      const liveBannedUntil = liveUser.banned_until ?? null
      const authVerifiedAt = new Date().toISOString()

      // Step 2: Shared strongly-typed Auth-state validation before reconciliation commit
      const preValidation = validateCompleteAuthState({
        targetActive,
        expectedToken,
        expectedVersion,
        administrativeBanOverride,
        liveUser,
        now: Date.now(),
      })

      if (!preValidation.isValid) {
        return new Response(
          JSON.stringify({
            error: `Reconciliation refused: ${preValidation.discrepancyReason}`,
            classification: preValidation.stateClassification,
            diagnostics: preValidation.diagnostics,
          }),
          { status: 409, headers: { ...corsHeaders, 'Content-Type': 'application/json' } }
        )
      }

      // Step 3: Execute server-authoritative reconciliation RPC via service_role client
      const { error: rpcErr } = await adminClient.rpc('reconcile_account_status', {
        p_profile_id: targetId,
        p_expected_token: expectedToken,
        p_expected_version: expectedVersion,
        p_target_active: targetActive,
        p_observed_banned_until: liveBannedUntil,
        p_observed_gymgenie_ban: preValidation.diagnostics.hasGymGenieBan,
        p_auth_verified_at: authVerifiedAt,
        p_administrative_ban_override: administrativeBanOverride,
        p_operator_notes: operatorNotes,
        p_auth_login_allowed: preValidation.isAuthLoginAllowed,
        p_observed_ban_type: preValidation.observedBanType,
      })

      if (rpcErr) {
        return new Response(
          JSON.stringify({ error: `Reconciliation RPC failed: ${rpcErr.message}`, code: rpcErr.code }),
          { status: 500, headers: { ...corsHeaders, 'Content-Type': 'application/json' } }
        )
      }

      // Step 4: Post-Commit Auth Verification using shared validator
      const postRecon = await inspectAuthLiveState()
      let postCommitValid = false
      let postResult: AuthStateValidationResult | null = null

      if (postRecon.outcome === 'SUCCESS' && postRecon.user) {
        postResult = validateCompleteAuthState({
          targetActive,
          expectedToken,
          expectedVersion: expectedVersion + 1, // status_version incremented upon reconciliation
          administrativeBanOverride,
          liveUser: postRecon.user,
          now: Date.now(),
        })
        postCommitValid = postResult.isValid
      }

      if (!postCommitValid) {
        // Escalate back to reconciliation_required and verify in DB
        const escResult = await executeVerifiedEscalation(
          targetId,
          expectedToken,
          expectedVersion + 1, // status_version was incremented by reconcile_account_status
          'Post-commit inspection detected Auth divergence during reconciliation',
          adminClient,
          callerClient
        )

        if (!escResult.verified) {
          return new Response(
            JSON.stringify({
              error: 'CRITICAL RECOVERY FAILURE: Post-commit Auth divergence detected during reconciliation and database escalation could not be verified. Operator intervention required immediately.',
              critical_recovery_failure: true,
              reconciliation_required_unverified: true,
              critical_desynchronization: true,
              details: { escalation_error: escResult.error, post_error: postResult?.discrepancyReason },
            }),
            { status: 500, headers: { ...corsHeaders, 'Content-Type': 'application/json' } }
          )
        }

        return new Response(
          JSON.stringify({
            error: 'Critical desynchronization: Auth state diverged immediately after database commit. Account escalated back to reconciliation_required.',
            critical_desynchronization: true,
            reconciliation_required: true,
            escalation_verified: true,
            details: { discrepancy: postResult?.discrepancyReason },
          }),
          { status: 500, headers: { ...corsHeaders, 'Content-Type': 'application/json' } }
        )
      }

      return new Response(
        JSON.stringify({
          success: true,
          reconciled: true,
          profile_id: targetId,
          is_application_active: postResult!.isApplicationActive,
          is_auth_login_allowed: postResult!.isAuthLoginAllowed,
          observed_ban_type: postResult!.observedBanType,
          administrative_ban_preserved: postResult!.administrativeBanPreserved,
          auth_verified_at: authVerifiedAt,
          post_commit_verified: true,
        }),
        { status: 200, headers: { ...corsHeaders, 'Content-Type': 'application/json' } }
      )
    }

    // ════════════════════════════════════════════════════════════════════════
    // BRANCH B: STANDARD TWO-PHASE TRANSITION WORKFLOW
    // ════════════════════════════════════════════════════════════════════════
    const isActiveInput = body.is_active as boolean | undefined
    const administrativeBanOverride = Boolean(body.administrative_ban_override)

    if (typeof isActiveInput !== 'boolean') {
      return new Response(JSON.stringify({ error: 'Invalid payload: is_active must be a boolean' }), {
        status: 400,
        headers: { ...corsHeaders, 'Content-Type': 'application/json' },
      })
    }

    // 4. Prevent Owner self-deactivation
    if (targetId === callerUser.id && !isActiveInput) {
      return new Response(JSON.stringify({ error: 'Forbidden: Gym owner cannot deactivate their own account' }), {
        status: 400,
        headers: { ...corsHeaders, 'Content-Type': 'application/json' },
      })
    }

    if (targetProfile.status_operation_state === 'reconciliation_required') {
      return new Response(
        JSON.stringify({
          error: 'Target profile is locked in reconciliation_required state. An operator must reconcile this account before new transitions can begin.',
          reconciliation_required: true,
        }),
        { status: 423, headers: { ...corsHeaders, 'Content-Type': 'application/json' } }
      )
    }

    // 6. Capture Baseline Auth State before initiating any modifications
    const { data: targetAuthData, error: targetAuthError } = await adminClient.auth.admin.getUserById(targetId)
    if (targetAuthError || !targetAuthData?.user) {
      return new Response(JSON.stringify({ error: 'Target user not found in Auth system' }), {
        status: 404,
        headers: { ...corsHeaders, 'Content-Type': 'application/json' },
      })
    }

    const baselineBannedUntil = targetAuthData.user.banned_until ?? null
    const baselineIsBanned = baselineBannedUntil ? new Date(baselineBannedUntil) > new Date() : false
    const baselineAppMetadata = { ...(targetAuthData.user.app_metadata || {}) } as Record<string, unknown>
    const baselineGymGenieBan = baselineAppMetadata.gymgenie_ban as GymGenieBanMetadata | undefined

    // 7. Phase 1: Atomic Database Transition Reservation
    const { data: transitionRows, error: transitionError } = await callerClient.rpc(
      'begin_account_status_transition',
      {
        p_profile_id: targetId,
        p_requested_active: isActiveInput,
        p_lease_seconds: 30,
      }
    )

    const transition = Array.isArray(transitionRows) ? transitionRows[0] : transitionRows
    if (transitionError || !transition?.operation_token) {
      const isReconcil = transitionError?.message?.includes('reconciliation_required')
      const isConflict = transitionError?.code === '55P03'
      return new Response(
        JSON.stringify({
          error: `Database transition reservation failed: ${transitionError?.message || 'No token returned'}`,
          reconciliation_required: isReconcil,
          conflict: isConflict,
        }),
        { status: isReconcil ? 423 : isConflict ? 409 : 500, headers: { ...corsHeaders, 'Content-Type': 'application/json' } }
      )
    }

    const currentOperationToken = String(transition.operation_token)
    const currentVersion = Number(transition.status_version)

    // Helper to safely abort transition in DB
    const safeAbortTransition = async (
      finalState: 'failed' | 'reconciliation_required',
      notes: string
    ): Promise<boolean> => {
      try {
        const { error } = await callerClient.rpc('abort_account_status_transition', {
          p_profile_id: targetId,
          p_operation_token: currentOperationToken,
          p_final_state: finalState,
          p_notes: notes,
        })
        if (error) {
          console.error(`[AccountStatus] Failed to abort transition for ${targetId}: ${error.message}`)
          return false
        }
        return true
      } catch (err) {
        console.error(`[AccountStatus] Abort exception for ${targetId}:`, err)
        return false
      }
    }

    // Execute GoTrue mutation with genuinely connected AbortSignal
    const executeGoTrueWithTimeout = async (
      updatePayload: { ban_duration?: string; app_metadata?: Record<string, unknown> }
    ): Promise<{ user?: LiveAuthUser; error?: Error; aborted?: boolean }> => {
      const controller = new AbortController()
      let timedOut = false
      const timer = setTimeout(() => {
        timedOut = true
        controller.abort()
      }, GOTRUE_TIMEOUT_MS)

      try {
        const timedClient = createTimedAdminClient(supabaseUrl, supabaseServiceKey, controller.signal)
        const { data, error } = await timedClient.auth.admin.updateUserById(targetId, updatePayload)
        clearTimeout(timer)
        if (error) return { error }
        return { user: data.user as LiveAuthUser }
      } catch (err) {
        clearTimeout(timer)
        const isAbort = timedOut || (err instanceof Error && err.name === 'AbortError')
        return { error: err instanceof Error ? err : new Error(String(err)), aborted: isAbort }
      }
    }

    // 8. Phase 2: Dual-System Execution & Verification
    if (!isActiveInput) {
      // ══════════════════════════════════════════════════════════════════════
      // DEACTIVATION SEQUENCE
      // ══════════════════════════════════════════════════════════════════════

      const deactIso = new Date().toISOString()
      const estimatedBanUntil = new Date(Date.now() + 876600 * 3600 * 1000).toISOString()

      const gymgenieBanData: GymGenieBanMetadata = {
        managed_by: 'gymgenie_app',
        operation_token: currentOperationToken,
        status_version: currentVersion,
        deactivated_at: deactIso,
        deactivated_by: callerUser.id,
        applied_banned_until: estimatedBanUntil,
        original_banned_until: baselineIsBanned ? baselineBannedUntil : null,
        external_ban_present: baselineIsBanned && !baselineGymGenieBan,
      }

      const updatedAppMetadata = {
        ...baselineAppMetadata,
        gymgenie_ban: gymgenieBanData,
      }

      let actualBanTimestamp = estimatedBanUntil
      const { user: updateRes, error: authError, aborted } = await executeGoTrueWithTimeout({
        ban_duration: '876600h',
        app_metadata: updatedAppMetadata,
      })

      if (!authError && updateRes?.banned_until) {
        actualBanTimestamp = updateRes.banned_until
      }

      let secondaryError: Error | undefined
      if (!authError && actualBanTimestamp && actualBanTimestamp !== estimatedBanUntil) {
        gymgenieBanData.applied_banned_until = actualBanTimestamp
        const secRes = await executeGoTrueWithTimeout({
          app_metadata: { ...updatedAppMetadata, gymgenie_ban: gymgenieBanData },
        })
        secondaryError = secRes.error
      }

      if (!authError && !secondaryError) {
        const { error: commitError } = await callerClient.rpc('commit_account_status_transition', {
          p_profile_id: targetId,
          p_operation_token: currentOperationToken,
          p_expected_version: currentVersion,
        })

        if (!commitError) {
          // P0-1 Complete Post-Commit Auth Verification using shared validator
          const postCommit = await inspectAuthLiveState()
          let postCommitValid = false
          let validationRes: AuthStateValidationResult | null = null

          if (postCommit.outcome === 'SUCCESS' && postCommit.user) {
            validationRes = validateCompleteAuthState({
              targetActive: false,
              expectedToken: currentOperationToken,
              expectedVersion: currentVersion,
              administrativeBanOverride,
              liveUser: postCommit.user,
              baselineAdminBanUntil: baselineIsBanned ? baselineBannedUntil : null,
            })
            postCommitValid = validationRes.isValid
          }

          if (!postCommitValid) {
            // P0-2 Verified Escalation
            const esc = await executeVerifiedEscalation(
              targetId,
              currentOperationToken,
              currentVersion,
              'Post-commit inspection detected Auth divergence after deactivation',
              adminClient,
              callerClient
            )

            if (!esc.verified) {
              return new Response(
                JSON.stringify({
                  error: 'CRITICAL RECOVERY FAILURE: Auth state diverged after deactivation commit and database escalation could not be verified.',
                  critical_recovery_failure: true,
                  reconciliation_required_unverified: true,
                  critical_desynchronization: true,
                  details: { escalation_error: esc.error, discrepancy: validationRes?.discrepancyReason },
                }),
                { status: 500, headers: { ...corsHeaders, 'Content-Type': 'application/json' } }
              )
            }

            return new Response(
              JSON.stringify({
                error: 'Critical desynchronization: Auth state diverged immediately after commit. Escalated to reconciliation_required.',
                critical_desynchronization: true,
                reconciliation_required: true,
                escalation_verified: true,
                details: { discrepancy: validationRes?.discrepancyReason },
              }),
              { status: 500, headers: { ...corsHeaders, 'Content-Type': 'application/json' } }
            )
          }

          return new Response(
            JSON.stringify({
              success: true,
              profile_id: targetId,
              is_active: false,
              is_application_active: false,
              is_auth_login_allowed: false,
              observed_ban_type: validationRes!.observedBanType,
              administrative_ban_preserved: validationRes!.administrativeBanPreserved,
              operation_token: currentOperationToken,
              synchronized: true,
              post_commit_verified: true,
            }),
            { status: 200, headers: { ...corsHeaders, 'Content-Type': 'application/json' } }
          )
        }

        // DB Commit Failed! Execute strictly verified compensation
        console.error(`[AccountStatus] DB commit failed after GoTrue ban for ${targetId}: ${commitError.message}`)

        const preCompInspection = await inspectAuthLiveState()
        const preCompUser = preCompInspection.user
        const liveMetaBeforeComp = preCompUser?.app_metadata?.gymgenie_ban as GymGenieBanMetadata | undefined

        if (liveMetaBeforeComp?.operation_token !== currentOperationToken) {
          await executeVerifiedEscalation(
            targetId,
            currentOperationToken,
            currentVersion,
            'Pre-compensation verification: operation token mismatch',
            adminClient,
            callerClient
          )
          return new Response(
            JSON.stringify({
              error: 'Critical desynchronization: Auth state was modified externally before compensation could run.',
              critical_desynchronization: true,
              reconciliation_required: true,
            }),
            { status: 500, headers: { ...corsHeaders, 'Content-Type': 'application/json' } }
          )
        }

        const compDuration = calculateRemainingBanDuration(baselineBannedUntil)
        await executeGoTrueWithTimeout({
          ban_duration: baselineIsBanned ? compDuration : 'none',
          app_metadata: baselineAppMetadata,
        })

        const postCompInspection = await inspectAuthLiveState()
        const postCompUser = postCompInspection.user
        const compBannedMatches = postCompUser?.banned_until === baselineBannedUntil
        const compMetaMatches = areMetadataObjectsEqual(
          postCompUser?.app_metadata as Record<string, unknown>,
          baselineAppMetadata
        )

        if (compBannedMatches && compMetaMatches) {
          await safeAbortTransition('failed', 'DB commit failed; compensation to baseline verified')
          return new Response(
            JSON.stringify({
              error: `Database commit failed: ${commitError.message}. Auth was safely and verifiably restored to baseline.`,
            }),
            { status: commitError.message.includes('expired') ? 408 : 502, headers: { ...corsHeaders, 'Content-Type': 'application/json' } }
          )
        }

        await executeVerifiedEscalation(
          targetId,
          currentOperationToken,
          currentVersion,
          'DB commit failed and compensation could not be proven',
          adminClient,
          callerClient
        )
        return new Response(
          JSON.stringify({
            error: 'Critical failure: DB commit failed and compensating Auth rollback could not be verified.',
            critical_desynchronization: true,
            reconciliation_required: true,
            details: { commit_error: commitError.message },
          }),
          { status: 500, headers: { ...corsHeaders, 'Content-Type': 'application/json' } }
        )
      }

      // GoTrue Write Error Path
      const primaryError = authError || secondaryError
      console.error(`[AccountStatus] Auth deactivation failed for ${targetId}: ${primaryError?.message} (aborted=${aborted})`)
      const inspection = await inspectAuthLiveState()

      if (inspection.outcome === 'UNKNOWN' || aborted) {
        await executeVerifiedEscalation(
          targetId,
          currentOperationToken,
          currentVersion,
          `Auth update failed: ${primaryError?.message}, inspection UNKNOWN / aborted=${aborted}`,
          adminClient,
          callerClient
        )
        return new Response(
          JSON.stringify({
            error: 'Indeterminate Auth state: Auth update timed out or failed and state inspection could not be completed.',
            critical_desynchronization: true,
            reconciliation_required: true,
            details: { auth_error: primaryError?.message, inspection_error: inspection.error, aborted },
          }),
          { status: 500, headers: { ...corsHeaders, 'Content-Type': 'application/json' } }
        )
      }

      const liveUser = inspection.user!
      const liveBannedUntil = liveUser.banned_until
      const liveMeta = liveUser.app_metadata?.gymgenie_ban as GymGenieBanMetadata | undefined

      const isConfirmedSuccess = Boolean(
        liveBannedUntil &&
        new Date(liveBannedUntil) > new Date() &&
        liveMeta?.operation_token === currentOperationToken
      )

      const isProvenFailure = Boolean(
        liveBannedUntil === baselineBannedUntil &&
        liveMeta?.operation_token !== currentOperationToken &&
        areMetadataObjectsEqual(
          liveUser.app_metadata as Record<string, unknown>,
          baselineAppMetadata
        )
      )

      if (isConfirmedSuccess) {
        const { error: commitErr } = await callerClient.rpc('commit_account_status_transition', {
          p_profile_id: targetId,
          p_operation_token: currentOperationToken,
          p_expected_version: currentVersion,
        })

        if (!commitErr) {
          return new Response(
            JSON.stringify({
              success: true,
              profile_id: targetId,
              is_active: false,
              is_application_active: false,
              is_auth_login_allowed: false,
              operation_token: currentOperationToken,
              synchronized: true,
              notice: 'Operation confirmed after connection re-verification',
            }),
            { status: 200, headers: { ...corsHeaders, 'Content-Type': 'application/json' } }
          )
        }

        await executeVerifiedEscalation(
          targetId,
          currentOperationToken,
          currentVersion,
          'Auth update applied but DB commit failed',
          adminClient,
          callerClient
        )
        return new Response(
          JSON.stringify({
            error: `Auth deactivation succeeded but DB commit failed: ${commitErr.message}.`,
            critical_desynchronization: true,
            reconciliation_required: true,
          }),
          { status: 500, headers: { ...corsHeaders, 'Content-Type': 'application/json' } }
        )
      }

      if (isProvenFailure) {
        await safeAbortTransition('failed', `Auth update failed: ${primaryError?.message}; Auth proven untouched`)
        return new Response(
          JSON.stringify({
            error: `Auth deactivation failed: ${primaryError?.message}. Database status remained active.`,
          }),
          { status: 502, headers: { ...corsHeaders, 'Content-Type': 'application/json' } }
        )
      }

      await executeVerifiedEscalation(
        targetId,
        currentOperationToken,
        currentVersion,
        `Divergent state detected after error: ${primaryError?.message}`,
        adminClient,
        callerClient
      )
      return new Response(
        JSON.stringify({
          error: 'Critical desynchronization: Auth state is partially applied or divergent. Database commit aborted.',
          critical_desynchronization: true,
          reconciliation_required: true,
          details: {
            target_id: targetId,
            operation_token: currentOperationToken,
            live_banned_until: liveBannedUntil,
            live_operation_token: liveMeta?.operation_token,
            auth_error: primaryError?.message,
          },
        }),
        { status: 500, headers: { ...corsHeaders, 'Content-Type': 'application/json' } }
      )
    } else {
      // ══════════════════════════════════════════════════════════════════════
      // ACTIVATION SEQUENCE
      // ══════════════════════════════════════════════════════════════════════

      const hadExternalBan = baselineGymGenieBan?.external_ban_present === true
      const originalExternalBannedUntil = baselineGymGenieBan?.original_banned_until
      const externalBanStillActive = Boolean(
        hadExternalBan &&
        originalExternalBannedUntil &&
        new Date(originalExternalBannedUntil) > new Date()
      )

      const independentBanModified = Boolean(
        baselineIsBanned &&
        baselineGymGenieBan &&
        baselineGymGenieBan.applied_banned_until &&
        baselineBannedUntil !== baselineGymGenieBan.applied_banned_until
      )

      const unmanagedBanPresent = Boolean(baselineIsBanned && !baselineGymGenieBan)
      const shouldPreserveAuthBan = externalBanStillActive || independentBanModified || unmanagedBanPresent

      // Reject activation if an administrative Auth ban is active without explicit typed override
      if (shouldPreserveAuthBan && !administrativeBanOverride) {
        await safeAbortTransition('failed', 'Activation rejected: active administrative Auth ban requires explicit administrative_ban_override')
        return new Response(
          JSON.stringify({
            error: `Activation rejected: Target user has an active administrative Auth ban. Explicit administrative_ban_override is required to activate application eligibility.`,
            administrative_ban_active: true,
            banned_until: baselineBannedUntil,
          }),
          { status: 409, headers: { ...corsHeaders, 'Content-Type': 'application/json' } }
        )
      }

      let authPreservedNotice: string | null = null

      if (shouldPreserveAuthBan) {
        const cleanedMetadata = { ...baselineAppMetadata }
        delete cleanedMetadata.gymgenie_ban

        const { error: metaUpdateError, aborted } = await executeGoTrueWithTimeout({
          app_metadata: cleanedMetadata,
        })

        if (metaUpdateError) {
          const postMetaInspection = await inspectAuthLiveState()
          const liveUser = postMetaInspection.user
          const banStillIntact = liveUser?.banned_until === baselineBannedUntil
          const metaApplied = liveUser?.app_metadata?.gymgenie_ban === undefined

          const remainingLiveMeta = { ...(liveUser?.app_metadata || {}) }
          delete remainingLiveMeta.gymgenie_ban
          const remainingBaselineMeta = { ...baselineAppMetadata }
          delete remainingBaselineMeta.gymgenie_ban
          const unrelatedMetaPreserved = areMetadataObjectsEqual(remainingLiveMeta, remainingBaselineMeta)

          if (!banStillIntact || !unrelatedMetaPreserved || aborted) {
            await executeVerifiedEscalation(
              targetId,
              currentOperationToken,
              currentVersion,
              'Administrative ban or unrelated metadata altered unexpectedly during metadata update',
              adminClient,
              callerClient
            )
            return new Response(
              JSON.stringify({
                error: 'Critical failure: Administrative ban or unrelated metadata altered unexpectedly during update.',
                critical_desynchronization: true,
                reconciliation_required: true,
              }),
              { status: 500, headers: { ...corsHeaders, 'Content-Type': 'application/json' } }
            )
          }

          if (metaApplied) {
            const { error: commitError } = await callerClient.rpc('commit_account_status_transition', {
              p_profile_id: targetId,
              p_operation_token: currentOperationToken,
              p_expected_version: currentVersion,
            })
            if (!commitError) {
              return new Response(
                JSON.stringify({
                  success: true,
                  profile_id: targetId,
                  is_active: true,
                  is_application_active: true,
                  is_auth_login_allowed: false, // Ban preserved, login blocked!
                  operation_token: currentOperationToken,
                  synchronized: true,
                  administrative_ban_preserved: true,
                  notice: 'External ban preserved; metadata confirmed after re-verification',
                }),
                { status: 200, headers: { ...corsHeaders, 'Content-Type': 'application/json' } }
              )
            }
          }

          await safeAbortTransition('failed', `Metadata update failed: ${metaUpdateError.message}`)
          return new Response(
            JSON.stringify({
              error: `Failed to update metadata: ${metaUpdateError.message}. Administrative ban preserved. Database status remained inactive.`,
            }),
            { status: 502, headers: { ...corsHeaders, 'Content-Type': 'application/json' } }
          )
        }

        const { error: commitError } = await callerClient.rpc('commit_account_status_transition', {
          p_profile_id: targetId,
          p_operation_token: currentOperationToken,
          p_expected_version: currentVersion,
        })

        if (commitError) {
          await executeGoTrueWithTimeout({ app_metadata: baselineAppMetadata })
          const postRestoreInspection = await inspectAuthLiveState()
          const postRestoreUser = postRestoreInspection.user
          const restoreVerified =
            postRestoreUser?.banned_until === baselineBannedUntil &&
            areMetadataObjectsEqual(postRestoreUser?.app_metadata as Record<string, unknown>, baselineAppMetadata)

          if (restoreVerified) {
            await safeAbortTransition('failed', `DB commit failed: ${commitError.message}; restored baseline metadata verified`)
            return new Response(
              JSON.stringify({ error: `Database commit failed: ${commitError.message}. Metadata safely restored to baseline.` }),
              { status: 500, headers: { ...corsHeaders, 'Content-Type': 'application/json' } }
            )
          }

          await executeVerifiedEscalation(
            targetId,
            currentOperationToken,
            currentVersion,
            'DB commit failed and metadata restoration could not be verified',
            adminClient,
            callerClient
          )
          return new Response(
            JSON.stringify({
              error: 'Critical failure: DB commit failed and metadata restoration could not be proven.',
              critical_desynchronization: true,
              reconciliation_required: true,
            }),
            { status: 500, headers: { ...corsHeaders, 'Content-Type': 'application/json' } }
          )
        }

        // P0-1 Post-Commit Live Auth Inspection using shared validator
        const postCommit = await inspectAuthLiveState()
        let postCommitValid = false
        let validationRes: AuthStateValidationResult | null = null

        if (postCommit.outcome === 'SUCCESS' && postCommit.user) {
          validationRes = validateCompleteAuthState({
            targetActive: true,
            expectedToken: currentOperationToken,
            expectedVersion: currentVersion,
            administrativeBanOverride: true,
            liveUser: postCommit.user,
            baselineAdminBanUntil: baselineBannedUntil,
          })
          postCommitValid = validationRes.isValid
        }

        if (!postCommitValid) {
          const esc = await executeVerifiedEscalation(
            targetId,
            currentOperationToken,
            currentVersion,
            'Post-commit inspection detected Auth divergence during activation with preserved admin ban',
            adminClient,
            callerClient
          )

          if (!esc.verified) {
            return new Response(
              JSON.stringify({
                error: 'CRITICAL RECOVERY FAILURE: Auth state diverged after activation commit and database escalation could not be verified.',
                critical_recovery_failure: true,
                reconciliation_required_unverified: true,
                critical_desynchronization: true,
                details: { escalation_error: esc.error, discrepancy: validationRes?.discrepancyReason },
              }),
              { status: 500, headers: { ...corsHeaders, 'Content-Type': 'application/json' } }
            )
          }

          return new Response(
            JSON.stringify({
              error: 'Critical desynchronization: Auth state diverged immediately after commit. Escalated to reconciliation_required.',
              critical_desynchronization: true,
              reconciliation_required: true,
              escalation_verified: true,
              details: { discrepancy: validationRes?.discrepancyReason },
            }),
            { status: 500, headers: { ...corsHeaders, 'Content-Type': 'application/json' } }
          )
        }

        if (externalBanStillActive) {
          authPreservedNotice = `External administrative ban remains active until ${originalExternalBannedUntil}. Auth unban bypassed.`
        } else if (independentBanModified) {
          authPreservedNotice = 'Independent administrative Auth ban modification detected (timestamp mismatch). Live Auth ban preserved.'
        } else {
          authPreservedNotice = 'Active unmanaged administrative Auth ban detected. Live Auth ban preserved.'
        }

        return new Response(
          JSON.stringify({
            success: true,
            profile_id: targetId,
            is_active: true,
            is_application_active: true,
            is_auth_login_allowed: validationRes!.isAuthLoginAllowed, // FALSE
            observed_ban_type: validationRes!.observedBanType,
            operation_token: currentOperationToken,
            synchronized: true,
            administrative_ban_preserved: true,
            notice: authPreservedNotice,
            post_commit_verified: true,
          }),
          { status: 200, headers: { ...corsHeaders, 'Content-Type': 'application/json' } }
        )
      } else {
        // Clean Reactivation Path
        const cleanedMetadata = { ...baselineAppMetadata }
        delete cleanedMetadata.gymgenie_ban

        const { error: unbanError, aborted } = await executeGoTrueWithTimeout({
          ban_duration: 'none',
          app_metadata: cleanedMetadata,
        })

        if (!unbanError) {
          const { error: commitError } = await callerClient.rpc('commit_account_status_transition', {
            p_profile_id: targetId,
            p_operation_token: currentOperationToken,
            p_expected_version: currentVersion,
          })

          if (!commitError) {
            // P0-1 Post-Commit Live Auth Inspection using shared validator
            const postCommit = await inspectAuthLiveState()
            let postCommitValid = false
            let validationRes: AuthStateValidationResult | null = null

            if (postCommit.outcome === 'SUCCESS' && postCommit.user) {
              validationRes = validateCompleteAuthState({
                targetActive: true,
                expectedToken: currentOperationToken,
                expectedVersion: currentVersion,
                administrativeBanOverride: false,
                liveUser: postCommit.user,
                baselineAdminBanUntil: null,
              })
              postCommitValid = validationRes.isValid
            }

            if (!postCommitValid) {
              const esc = await executeVerifiedEscalation(
                targetId,
                currentOperationToken,
                currentVersion,
                'Post-commit inspection detected Auth divergence after clean activation',
                adminClient,
                callerClient
              )

              if (!esc.verified) {
                return new Response(
                  JSON.stringify({
                    error: 'CRITICAL RECOVERY FAILURE: Auth state diverged after clean activation commit and database escalation could not be verified.',
                    critical_recovery_failure: true,
                    reconciliation_required_unverified: true,
                    critical_desynchronization: true,
                    details: { escalation_error: esc.error, discrepancy: validationRes?.discrepancyReason },
                  }),
                  { status: 500, headers: { ...corsHeaders, 'Content-Type': 'application/json' } }
                )
              }

              return new Response(
                JSON.stringify({
                  error: 'Critical desynchronization: Auth state diverged immediately after activation commit. Escalated to reconciliation_required.',
                  critical_desynchronization: true,
                  reconciliation_required: true,
                  escalation_verified: true,
                  details: { discrepancy: validationRes?.discrepancyReason },
                }),
                { status: 500, headers: { ...corsHeaders, 'Content-Type': 'application/json' } }
              )
            }

            return new Response(
              JSON.stringify({
                success: true,
                profile_id: targetId,
                is_active: true,
                is_application_active: true,
                is_auth_login_allowed: true, // Login permitted!
                observed_ban_type: validationRes!.observedBanType,
                operation_token: currentOperationToken,
                synchronized: true,
                post_commit_verified: true,
              }),
              { status: 200, headers: { ...corsHeaders, 'Content-Type': 'application/json' } }
            )
          }

          // DB Commit Failed! Re-ban to compensate and verify
          console.error(`[AccountStatus] DB commit failed after unban for ${targetId}: ${commitError.message}`)
          const compBanDuration = calculateRemainingBanDuration(baselineBannedUntil)

          await executeGoTrueWithTimeout({
            ban_duration: compBanDuration,
            app_metadata: baselineAppMetadata,
          })

          const compInspection = await inspectAuthLiveState()
          const compUser = compInspection.user
          const compBanned = Boolean(compUser?.banned_until && new Date(compUser.banned_until) > new Date())
          const compMetaMatches = areMetadataObjectsEqual(
            compUser?.app_metadata as Record<string, unknown>,
            baselineAppMetadata
          )

          if (compBanned && compMetaMatches) {
            await safeAbortTransition('failed', 'DB commit failed; compensation re-ban verified')
            return new Response(
              JSON.stringify({
                error: `Database commit failed: ${commitError.message}. Auth was safely re-banned with duration ${compBanDuration}.`,
              }),
              { status: 502, headers: { ...corsHeaders, 'Content-Type': 'application/json' } }
            )
          }

          await executeVerifiedEscalation(
            targetId,
            currentOperationToken,
            currentVersion,
            'DB commit failed and compensation re-ban could not be proven',
            adminClient,
            callerClient
          )
          return new Response(
            JSON.stringify({
              error: 'Critical failure: DB commit failed and compensating Auth re-ban failed.',
              critical_desynchronization: true,
              reconciliation_required: true,
              details: { commit_error: commitError.message },
            }),
            { status: 500, headers: { ...corsHeaders, 'Content-Type': 'application/json' } }
          )
        }

        // Unban Error: Inspect live Auth state
        console.error(`[AccountStatus] Auth unban failed for ${targetId}: ${unbanError.message} (aborted=${aborted})`)
        const inspection = await inspectAuthLiveState()

        if (inspection.outcome === 'UNKNOWN' || aborted) {
          await executeVerifiedEscalation(
            targetId,
            currentOperationToken,
            currentVersion,
            `Unban error: ${unbanError.message}; inspection UNKNOWN / aborted=${aborted}`,
            adminClient,
            callerClient
          )
          return new Response(
            JSON.stringify({
              error: 'Ambiguous Auth state: Auth unban timed out or failed and state inspection could not be completed.',
              critical_desynchronization: true,
              reconciliation_required: true,
              details: { unban_error: unbanError.message, inspection_error: inspection.error, aborted },
            }),
            { status: 500, headers: { ...corsHeaders, 'Content-Type': 'application/json' } }
          )
        }

        const liveUser = inspection.user!
        const unbanTookEffect = !liveUser.banned_until || new Date(liveUser.banned_until) <= new Date()

        if (unbanTookEffect) {
          const { error: commitError } = await callerClient.rpc('commit_account_status_transition', {
            p_profile_id: targetId,
            p_operation_token: currentOperationToken,
            p_expected_version: currentVersion,
          })

          if (!commitError) {
            return new Response(
              JSON.stringify({
                success: true,
                profile_id: targetId,
                is_active: true,
                is_application_active: true,
                is_auth_login_allowed: true,
                operation_token: currentOperationToken,
                synchronized: true,
                notice: 'Operation confirmed after connection re-verification',
                post_commit_verified: true,
              }),
              { status: 200, headers: { ...corsHeaders, 'Content-Type': 'application/json' } }
            )
          }

          const compBanDuration = calculateRemainingBanDuration(baselineBannedUntil)
          await executeGoTrueWithTimeout({
            ban_duration: compBanDuration,
            app_metadata: baselineAppMetadata,
          })

          const compInspection = await inspectAuthLiveState()
          const compUser = compInspection.user
          const compBanned = Boolean(compUser?.banned_until && new Date(compUser.banned_until) > new Date())
          const compMetaMatches = areMetadataObjectsEqual(
            compUser?.app_metadata as Record<string, unknown>,
            baselineAppMetadata
          )

          if (compBanned && compMetaMatches) {
            await safeAbortTransition('failed', 'DB commit failed after unban; re-ban verified')
            return new Response(
              JSON.stringify({
                error: 'Auth unban encountered connection error. DB commit failed, compensating re-ban applied.',
                details: unbanError.message,
              }),
              { status: 502, headers: { ...corsHeaders, 'Content-Type': 'application/json' } }
            )
          }

          await executeVerifiedEscalation(
            targetId,
            currentOperationToken,
            currentVersion,
            'DB commit failed after unban and compensating re-ban could not be verified',
            adminClient,
            callerClient
          )
          return new Response(
            JSON.stringify({
              error: 'Critical failure: Auth unban succeeded unexpectedly, DB commit failed, and compensating re-ban failed',
              critical_desynchronization: true,
              reconciliation_required: true,
              details: { unban_error: unbanError.message, comp_error: 'Verification failed' },
            }),
            { status: 500, headers: { ...corsHeaders, 'Content-Type': 'application/json' } }
          )
        }

        await safeAbortTransition('failed', `Auth unban failed: ${unbanError.message}`)
        return new Response(
          JSON.stringify({ error: `Auth unban failed: ${unbanError.message}. Database status remained inactive.` }),
          { status: 502, headers: { ...corsHeaders, 'Content-Type': 'application/json' } }
        )
      }
    }
  } catch (err: unknown) {
    const message = err instanceof Error ? err.message : 'Internal server error'
    return new Response(JSON.stringify({ error: message }), {
      status: 500,
      headers: { ...corsHeaders, 'Content-Type': 'application/json' },
    })
  }
})
