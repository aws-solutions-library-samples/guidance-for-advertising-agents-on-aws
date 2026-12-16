/**
 * The user id sent with agent calls. A password user has the sign-in email in
 * Amplify's sign-in details; an SSO user has none, so the email comes from the ID
 * token, and the username is the last fallback.
 *
 * Pure function with no Angular or SDK imports.
 */

export const ANONYMOUS_AGENT_USER_ID = 'anonymous';

export interface AgentUserIdSources {
  /** `signInDetails.loginId` from Amplify's current user (password sign-in only). */
  loginId?: string | null;
  /** The `email` claim of the current session's ID token. */
  email?: string | null;
  /** The Cognito username of the current user. */
  username?: string | null;
}

/** The first non-empty of the sign-in email, the ID token email and the username, else `anonymous`. */
export function resolveAgentUserId(sources: AgentUserIdSources): string {
  for (const candidate of [sources.loginId, sources.email, sources.username]) {
    if (typeof candidate === 'string' && candidate.trim()) {
      return candidate;
    }
  }
  return ANONYMOUS_AGENT_USER_ID;
}
