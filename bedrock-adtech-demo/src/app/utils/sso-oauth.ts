/**
 * Browser side of sign-in with SSO: the OAuth 2.0 authorization code flow with PKCE
 * (RFC 7636) and a `state` value, against the user pool's hosted UI domain.
 *
 * Pure functions with no Angular imports. Crypto and storage are arguments, so specs
 * can pass Node's WebCrypto and an in-memory store.
 */

/** sessionStorage key of the sign-in this tab started and has not finished. */
export const PENDING_SSO_SIGN_IN_KEY = 'sso.pendingSignIn';

/** Scopes the SSO button asks the user pool for. */
export const SSO_SCOPES = 'openid email profile';

/** The part of the Web Storage API that the pending sign-in uses. */
export type KeyValueStorage = Pick<Storage, 'getItem' | 'setItem' | 'removeItem'>;

/** What the callback needs to finish a sign-in that this tab started. */
export interface PendingSsoSignIn {
  state: string;
  codeVerifier: string;
}

export interface AuthorizeUrlOptions {
  /** Full host, such as `my-pool.auth.us-east-1.amazoncognito.com`. */
  cognitoDomain: string;
  clientId: string;
  redirectUri: string;
  /** Provider name as registered in the user pool; the hosted UI forwards straight to it. */
  identityProvider: string;
  state: string;
  codeChallenge: string;
}

export interface TokenRequestOptions {
  clientId: string;
  code: string;
  redirectUri: string;
  codeVerifier: string;
}

export type SsoCallbackResult =
  | { ok: true; code: string; codeVerifier: string }
  | { ok: false; error: string };

/** Longest provider error text shown on the login page. */
const MAX_PROVIDER_ERROR_LENGTH = 200;

/** A bare host name: the configured domain becomes the host of the authorize and token URLs. */
const COGNITO_DOMAIN_PATTERN = /^[a-z0-9.-]+$/i;

/** Base64url without padding (RFC 4648 section 5), the encoding PKCE uses. */
export function base64UrlEncode(bytes: Uint8Array): string {
  let binary = '';
  for (const byte of bytes) {
    binary += String.fromCharCode(byte);
  }
  return btoa(binary).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
}

/** A random base64url string made from `byteLength` random bytes (32 bytes give 43 characters). */
export function randomUrlSafeString(byteLength = 32, cryptoImpl: Crypto = globalThis.crypto): string {
  return base64UrlEncode(cryptoImpl.getRandomValues(new Uint8Array(byteLength)));
}

/** The S256 code challenge for a code verifier: base64url(SHA-256(verifier)). */
export async function createCodeChallenge(
  codeVerifier: string,
  cryptoImpl: Crypto = globalThis.crypto
): Promise<string> {
  const digest = await cryptoImpl.subtle.digest('SHA-256', new TextEncoder().encode(codeVerifier));
  return base64UrlEncode(new Uint8Array(digest));
}

/** A new state and code verifier, and the code challenge to send with them. */
export async function createPendingSignIn(
  cryptoImpl: Crypto = globalThis.crypto
): Promise<{ pending: PendingSsoSignIn; codeChallenge: string }> {
  const pending: PendingSsoSignIn = {
    state: randomUrlSafeString(32, cryptoImpl),
    codeVerifier: randomUrlSafeString(32, cryptoImpl),
  };
  return { pending, codeChallenge: await createCodeChallenge(pending.codeVerifier, cryptoImpl) };
}

function cognitoEndpoint(cognitoDomain: string, path: string): URL {
  if (!COGNITO_DOMAIN_PATTERN.test(cognitoDomain || '')) {
    throw new Error('The SSO domain in the configuration is not a host name');
  }
  return new URL(`https://${cognitoDomain}${path}`);
}

/** The hosted UI authorize URL, which sends the browser straight to the identity provider. */
export function buildAuthorizeUrl(options: AuthorizeUrlOptions): string {
  const url = cognitoEndpoint(options.cognitoDomain, '/oauth2/authorize');
  url.search = new URLSearchParams({
    response_type: 'code',
    client_id: options.clientId,
    redirect_uri: options.redirectUri,
    identity_provider: options.identityProvider,
    scope: SSO_SCOPES,
    state: options.state,
    code_challenge: options.codeChallenge,
    code_challenge_method: 'S256',
  }).toString();
  return url.toString();
}

/** The token endpoint of a hosted UI domain. */
export function buildTokenUrl(cognitoDomain: string): string {
  return cognitoEndpoint(cognitoDomain, '/oauth2/token').toString();
}

/** Form body of the code exchange. The verifier proves this tab sent the code challenge. */
export function buildTokenRequestBody(options: TokenRequestOptions): URLSearchParams {
  return new URLSearchParams({
    grant_type: 'authorization_code',
    client_id: options.clientId,
    code: options.code,
    redirect_uri: options.redirectUri,
    code_verifier: options.codeVerifier,
  });
}

export function savePendingSignIn(storage: KeyValueStorage, pending: PendingSsoSignIn): void {
  storage.setItem(PENDING_SSO_SIGN_IN_KEY, JSON.stringify(pending));
}

/** Read and remove the pending sign-in, so that each one is finished at most once. */
export function takePendingSignIn(storage: KeyValueStorage): PendingSsoSignIn | null {
  const stored = storage.getItem(PENDING_SSO_SIGN_IN_KEY);
  storage.removeItem(PENDING_SSO_SIGN_IN_KEY);
  if (!stored) {
    return null;
  }
  try {
    const parsed = JSON.parse(stored);
    if (typeof parsed?.state === 'string' && parsed.state &&
        typeof parsed?.codeVerifier === 'string' && parsed.codeVerifier) {
      return { state: parsed.state, codeVerifier: parsed.codeVerifier };
    }
  } catch {
    // A stored value that is not JSON counts as no pending sign-in.
  }
  return null;
}

/**
 * Read the query string the hosted UI redirected back with: the code and the verifier to
 * exchange it with, or the message to show. Provider error text is shown only while this
 * tab has a sign-in pending, so a crafted link cannot put its words on the page; Cognito's
 * error redirects can omit state, so a missing state does not hide the text.
 */
export function readSsoCallback(search: string, pending: PendingSsoSignIn | null): SsoCallbackResult {
  const params = new URLSearchParams(search);
  const returnedState = params.get('state');
  const matchesPending = !!pending && returnedState === pending.state;

  const providerError = params.get('error');
  if (providerError) {
    const isOwnResponse = !!pending && (returnedState === null || matchesPending);
    return {
      ok: false,
      error: isOwnResponse
        ? `Sign-in with SSO failed: ${describeProviderError(providerError, params.get('error_description'))}`
        : 'Sign-in with SSO did not complete. Please try again.',
    };
  }

  const code = params.get('code');
  if (!code) {
    return { ok: false, error: 'The SSO response had no authorization code. Please try again.' };
  }
  if (!pending) {
    return { ok: false, error: 'This SSO sign-in was not started in this browser tab. Please try again.' };
  }
  if (!matchesPending) {
    return { ok: false, error: 'The SSO response did not match the sign-in request. Please try again.' };
  }
  return { ok: true, code, codeVerifier: pending.codeVerifier };
}

/** Provider text as one short line: whitespace collapsed and the length capped. */
function describeProviderError(error: string, description: string | null): string {
  const text = (description || error).replace(/\s+/g, ' ').trim();
  return text.length > MAX_PROVIDER_ERROR_LENGTH ? `${text.slice(0, MAX_PROVIDER_ERROR_LENGTH)}...` : text;
}

/**
 * True for `/` and `/login`, the paths whose routes render the login page
 * (`app-routing.module.ts`). One trailing slash is ignored, as the Angular router ignores it.
 */
export function isLoginPagePath(pathname: string): boolean {
  const path = pathname.endsWith('/') ? pathname.slice(0, -1) : pathname;
  return path === '' || path === '/login';
}
