// Shared Strongly-Typed Auth-State Validator
// GymGenie Version 5.5: Unified Validation across Toggle and Reconciliation paths

export interface GymGenieBanMetadata {
  managed_by: 'gymgenie_app'
  operation_token: string
  status_version: number
  deactivated_at: string
  deactivated_by: string
  applied_banned_until: string
  original_banned_until: string | null
  external_ban_present: boolean
}

export interface LiveAuthUser {
  id: string
  banned_until?: string | null
  app_metadata: Record<string, unknown>
}

export interface AuthStateValidationParams {
  targetActive: boolean
  expectedToken: string
  expectedVersion: number
  administrativeBanOverride: boolean
  liveUser: LiveAuthUser | null | undefined
  now?: number
  baselineAdminBanUntil?: string | null
}

export type AuthStateClassification =
  | 'DEACTIVATED_CLEAN'
  | 'DEACTIVATED_COEXISTING_ADMIN_BAN'
  | 'ACTIVATED_CLEAN'
  | 'ACTIVATED_ADMIN_BAN_PRESERVED'
  | 'DIVERGENT'

export interface AuthStateValidationResult {
  isValid: boolean
  stateClassification: AuthStateClassification
  discrepancyReason?: string
  isApplicationActive: boolean
  isAuthLoginAllowed: boolean
  observedBanType: 'NONE' | 'GYMGENIE_ONLY' | 'ADMIN_ONLY' | 'COEXISTING'
  banExpiredNaturally: boolean
  administrativeBanPreserved: boolean
  diagnostics: {
    liveBannedUntil: string | null
    isBannedNow: boolean
    hasGymGenieBan: boolean
    hasActiveAdminBan: boolean
    gymgenieTokenMatches: boolean
    gymgenieVersionMatches: boolean
  }
}

/**
 * Validates the complete live GoTrue state against the committed or intended application state.
 * Shared by both toggle-account-status and reconcile-account-status paths.
 */
export function validateCompleteAuthState(params: AuthStateValidationParams): AuthStateValidationResult {
  const {
    targetActive,
    expectedToken,
    expectedVersion,
    administrativeBanOverride,
    liveUser,
    now = Date.now(),
    baselineAdminBanUntil = null,
  } = params

  if (!liveUser) {
    return {
      isValid: false,
      stateClassification: 'DIVERGENT',
      discrepancyReason: 'Live Auth user is null or undefined (user not found in Auth system)',
      isApplicationActive: targetActive,
      isAuthLoginAllowed: false,
      observedBanType: 'NONE',
      banExpiredNaturally: false,
      administrativeBanPreserved: false,
      diagnostics: {
        liveBannedUntil: null,
        isBannedNow: false,
        hasGymGenieBan: false,
        hasActiveAdminBan: false,
        gymgenieTokenMatches: false,
        gymgenieVersionMatches: false,
      },
    }
  }

  const liveBannedUntil = liveUser.banned_until ?? null
  const isBannedNow = Boolean(liveBannedUntil && new Date(liveBannedUntil).getTime() > now)

  const rawGymGenieBan = liveUser.app_metadata?.gymgenie_ban as Record<string, unknown> | undefined
  const hasGymGenieBan = Boolean(rawGymGenieBan && rawGymGenieBan.managed_by === 'gymgenie_app')
  const gymgenieTokenMatches = rawGymGenieBan?.operation_token === expectedToken
  const gymgenieVersionMatches = rawGymGenieBan?.status_version === expectedVersion

  // Evaluate presence of an active independent administrative ban
  let hasActiveAdminBan = false
  if (isBannedNow) {
    if (!hasGymGenieBan) {
      hasActiveAdminBan = true
    } else {
      // Coexisting: both gymgenie_ban and external ban are present
      const appliedTimestamp = rawGymGenieBan?.applied_banned_until as string | undefined
      const externalPresent = rawGymGenieBan?.external_ban_present === true
      const origBannedUntil = rawGymGenieBan?.original_banned_until as string | null | undefined
      const origActive = Boolean(origBannedUntil && new Date(origBannedUntil).getTime() > now)

      if (externalPresent && origActive) {
        hasActiveAdminBan = true
      } else if (appliedTimestamp && liveBannedUntil !== appliedTimestamp) {
        hasActiveAdminBan = true
      }
    }
  }

  let observedBanType: 'NONE' | 'GYMGENIE_ONLY' | 'ADMIN_ONLY' | 'COEXISTING' = 'NONE'
  if (hasGymGenieBan && hasActiveAdminBan) {
    observedBanType = 'COEXISTING'
  } else if (hasGymGenieBan) {
    observedBanType = 'GYMGENIE_ONLY'
  } else if (hasActiveAdminBan) {
    observedBanType = 'ADMIN_ONLY'
  }

  // Check if an administrative ban expired naturally between inspections
  let banExpiredNaturally = false
  if (baselineAdminBanUntil) {
    const baselineExpiryTime = new Date(baselineAdminBanUntil).getTime()
    if (!isNaN(baselineExpiryTime) && baselineExpiryTime <= now) {
      banExpiredNaturally = true
    }
  }

  // ══════════════════════════════════════════════════════════════════════════
  // CASE 1: TARGET IS DEACTIVATED (profiles.is_active === false)
  // ══════════════════════════════════════════════════════════════════════════
  if (targetActive === false) {
    if (!isBannedNow) {
      return {
        isValid: false,
        stateClassification: 'DIVERGENT',
        discrepancyReason: 'Target is deactivated but live Auth is unbanned (banned_until is null or expired)',
        isApplicationActive: false,
        isAuthLoginAllowed: true, // Login would erroneously succeed
        observedBanType,
        banExpiredNaturally,
        administrativeBanPreserved: false,
        diagnostics: { liveBannedUntil, isBannedNow, hasGymGenieBan, hasActiveAdminBan, gymgenieTokenMatches, gymgenieVersionMatches },
      }
    }

    if (!hasGymGenieBan) {
      return {
        isValid: false,
        stateClassification: 'DIVERGENT',
        discrepancyReason: 'Target is deactivated and banned, but app_metadata.gymgenie_ban is missing (unmanaged ban only)',
        isApplicationActive: false,
        isAuthLoginAllowed: false,
        observedBanType,
        banExpiredNaturally,
        administrativeBanPreserved: false,
        diagnostics: { liveBannedUntil, isBannedNow, hasGymGenieBan, hasActiveAdminBan, gymgenieTokenMatches, gymgenieVersionMatches },
      }
    }

    if (!gymgenieTokenMatches) {
      return {
        isValid: false,
        stateClassification: 'DIVERGENT',
        discrepancyReason: `gymgenie_ban operation_token (${rawGymGenieBan?.operation_token}) does not match expected token (${expectedToken})`,
        isApplicationActive: false,
        isAuthLoginAllowed: false,
        observedBanType,
        banExpiredNaturally,
        administrativeBanPreserved: false,
        diagnostics: { liveBannedUntil, isBannedNow, hasGymGenieBan, hasActiveAdminBan, gymgenieTokenMatches, gymgenieVersionMatches },
      }
    }

    if (!gymgenieVersionMatches) {
      return {
        isValid: false,
        stateClassification: 'DIVERGENT',
        discrepancyReason: `gymgenie_ban status_version (${rawGymGenieBan?.status_version}) does not match expected version (${expectedVersion})`,
        isApplicationActive: false,
        isAuthLoginAllowed: false,
        observedBanType,
        banExpiredNaturally,
        administrativeBanPreserved: false,
        diagnostics: { liveBannedUntil, isBannedNow, hasGymGenieBan, hasActiveAdminBan, gymgenieTokenMatches, gymgenieVersionMatches },
      }
    }

    const classification: AuthStateClassification = hasActiveAdminBan
      ? 'DEACTIVATED_COEXISTING_ADMIN_BAN'
      : 'DEACTIVATED_CLEAN'

    return {
      isValid: true,
      stateClassification: classification,
      isApplicationActive: false,
      isAuthLoginAllowed: false,
      observedBanType,
      banExpiredNaturally,
      administrativeBanPreserved: hasActiveAdminBan,
      diagnostics: { liveBannedUntil, isBannedNow, hasGymGenieBan, hasActiveAdminBan, gymgenieTokenMatches, gymgenieVersionMatches },
    }
  }

  // ══════════════════════════════════════════════════════════════════════════
  // CASE 2: TARGET IS ACTIVATED (profiles.is_active === true)
  // ══════════════════════════════════════════════════════════════════════════
  if (hasGymGenieBan) {
    return {
      isValid: false,
      stateClassification: 'DIVERGENT',
      discrepancyReason: 'Target is active but app_metadata.gymgenie_ban is still present in Auth',
      isApplicationActive: true,
      isAuthLoginAllowed: false,
      observedBanType,
      banExpiredNaturally,
      administrativeBanPreserved: false,
      diagnostics: { liveBannedUntil, isBannedNow, hasGymGenieBan, hasActiveAdminBan, gymgenieTokenMatches, gymgenieVersionMatches },
    }
  }

  // Subcase 2A: Clean activation (No administrative ban present or expected)
  if (!isBannedNow) {
    return {
      isValid: true,
      stateClassification: 'ACTIVATED_CLEAN',
      isApplicationActive: true,
      isAuthLoginAllowed: true, // Application membership active AND login allowed
      observedBanType: 'NONE',
      banExpiredNaturally,
      administrativeBanPreserved: false,
      diagnostics: { liveBannedUntil, isBannedNow, hasGymGenieBan, hasActiveAdminBan, gymgenieTokenMatches, gymgenieVersionMatches },
    }
  }

  // Subcase 2B: Active Auth ban exists while activating
  if (!administrativeBanOverride) {
    return {
      isValid: false,
      stateClassification: 'DIVERGENT',
      discrepancyReason: `Target is active but has an active administrative Auth ban until ${liveBannedUntil} without explicit administrative_ban_override`,
      isApplicationActive: true,
      isAuthLoginAllowed: false,
      observedBanType,
      banExpiredNaturally,
      administrativeBanPreserved: false,
      diagnostics: { liveBannedUntil, isBannedNow, hasGymGenieBan, hasActiveAdminBan, gymgenieTokenMatches, gymgenieVersionMatches },
    }
  }

  // Subcase 2C: Activation with administrative_ban_override=true (Admin ban preserved)
  if (baselineAdminBanUntil && liveBannedUntil !== baselineAdminBanUntil && !banExpiredNaturally) {
    return {
      isValid: false,
      stateClassification: 'DIVERGENT',
      discrepancyReason: `Administrative ban timestamp was unexpectedly modified out-of-band: expected ${baselineAdminBanUntil}, observed ${liveBannedUntil}`,
      isApplicationActive: true,
      isAuthLoginAllowed: false,
      observedBanType,
      banExpiredNaturally,
      administrativeBanPreserved: false,
      diagnostics: { liveBannedUntil, isBannedNow, hasGymGenieBan, hasActiveAdminBan, gymgenieTokenMatches, gymgenieVersionMatches },
    }
  }

  return {
    isValid: true,
    stateClassification: 'ACTIVATED_ADMIN_BAN_PRESERVED',
    isApplicationActive: true,  // Application eligibility active (e.g. gym member/billing)
    isAuthLoginAllowed: false,  // CRITICAL: Login session blocked by independent Auth ban!
    observedBanType: 'ADMIN_ONLY',
    banExpiredNaturally,
    administrativeBanPreserved: true,
    diagnostics: { liveBannedUntil, isBannedNow, hasGymGenieBan, hasActiveAdminBan, gymgenieTokenMatches, gymgenieVersionMatches },
  }
}
