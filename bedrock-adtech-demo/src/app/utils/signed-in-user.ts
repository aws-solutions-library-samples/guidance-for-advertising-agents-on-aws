/**
 * Amplify sets `signInDetails.loginId` only for a password sign-in, and a sign-in through
 * the hosted UI leaves it empty, so the name the UI shows is filled from the ID token.
 *
 * Pure function with no Angular or SDK imports.
 */

/** The fields of Amplify's `AuthUser` that the sign-in name comes from. */
export interface SignedInUserFields {
  username?: string;
  signInDetails?: { loginId?: string };
}

/**
 * The user unchanged when it has a `loginId`; otherwise a copy whose `loginId` is the ID
 * token's `email`, else the username. A user with neither is returned unchanged.
 */
export function withLoginId<T extends SignedInUserFields>(
  user: T | null | undefined,
  idTokenPayload?: Record<string, unknown> | null
): T | null {
  if (!user) {
    return null;
  }
  if (isNonBlankString(user.signInDetails?.loginId)) {
    return user;
  }
  const email = idTokenPayload?.['email'];
  const loginId = isNonBlankString(email) ? email : user.username;
  if (!isNonBlankString(loginId)) {
    return user;
  }
  return { ...user, signInDetails: { ...user.signInDetails, loginId } };
}

function isNonBlankString(value: unknown): value is string {
  return typeof value === 'string' && value.trim() !== '';
}
