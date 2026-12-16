import { webcrypto } from 'crypto';
import {
  KeyValueStorage,
  PENDING_SSO_SIGN_IN_KEY,
  buildAuthorizeUrl,
  buildTokenRequestBody,
  buildTokenUrl,
  createCodeChallenge,
  createPendingSignIn,
  isLoginPagePath,
  readSsoCallback,
  savePendingSignIn,
  takePendingSignIn,
} from './sso-oauth';

// Node's WebCrypto, so the specs do not depend on the Node version exposing globalThis.crypto.
const testCrypto = webcrypto as unknown as Crypto;

const DOMAIN = 'example-1234.auth.us-east-1.amazoncognito.com';
const REDIRECT_URI = 'https://localhost:4200/';

function memoryStorage(): KeyValueStorage {
  const items = new Map<string, string>();
  return {
    getItem: (key: string) => items.get(key) ?? null,
    setItem: (key: string, value: string) => {
      items.set(key, value);
    },
    removeItem: (key: string) => {
      items.delete(key);
    },
  };
}

describe('sso-oauth', () => {
  it('derives the RFC 7636 appendix B code challenge from its code verifier', async () => {
    await expect(createCodeChallenge('dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk', testCrypto))
      .resolves.toBe('E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM');
  });

  it('creates a pending sign-in whose challenge belongs to its verifier', async () => {
    const { pending, codeChallenge } = await createPendingSignIn(testCrypto);

    expect(pending.codeVerifier).toMatch(/^[A-Za-z0-9_-]{43}$/);
    expect(pending.state).toMatch(/^[A-Za-z0-9_-]{43}$/);
    expect(pending.state).not.toBe(pending.codeVerifier);
    await expect(createCodeChallenge(pending.codeVerifier, testCrypto)).resolves.toBe(codeChallenge);
  });

  it('builds an authorize URL with the state, the S256 challenge, the provider and the redirect URI', () => {
    const url = new URL(buildAuthorizeUrl({
      cognitoDomain: DOMAIN,
      clientId: 'test-client',
      redirectUri: REDIRECT_URI,
      identityProvider: 'ExampleIdP',
      state: 'test-state',
      codeChallenge: 'test-challenge',
    }));

    expect(`${url.origin}${url.pathname}`).toBe(`https://${DOMAIN}/oauth2/authorize`);
    expect(Object.fromEntries(url.searchParams)).toEqual({
      response_type: 'code',
      client_id: 'test-client',
      redirect_uri: REDIRECT_URI,
      identity_provider: 'ExampleIdP',
      scope: 'openid email profile',
      state: 'test-state',
      code_challenge: 'test-challenge',
      code_challenge_method: 'S256',
    });
  });

  it('refuses a configured domain that is not a bare host name', () => {
    expect(() => buildTokenUrl('evil.example.com/path?')).toThrow('not a host name');
  });

  it('returns the code for a matching callback and removes the pending sign-in', () => {
    const storage = memoryStorage();
    savePendingSignIn(storage, { state: 'test-state', codeVerifier: 'test-verifier' });

    const result = readSsoCallback('?code=test-code&state=test-state', takePendingSignIn(storage));

    expect(result).toEqual({ ok: true, code: 'test-code', codeVerifier: 'test-verifier' });
    expect(storage.getItem(PENDING_SSO_SIGN_IN_KEY)).toBeNull();
    expect(takePendingSignIn(storage)).toBeNull();
  });

  it('rejects a callback whose state does not match, without echoing the code', () => {
    const result = readSsoCallback('?code=test-code&state=other-state', {
      state: 'test-state',
      codeVerifier: 'test-verifier',
    });

    expect(result.ok).toBe(false);
    expect(JSON.stringify(result)).not.toContain('test-code');
    expect(JSON.stringify(result)).not.toContain('test-verifier');
  });

  it('rejects a callback when this tab started no sign-in', () => {
    const storage = memoryStorage();

    const result = readSsoCallback('?code=test-code&state=test-state', takePendingSignIn(storage));

    expect(result).toEqual({ ok: false, error: expect.stringContaining('not started in this browser tab') });
  });

  it('shows the error the provider returned for this tab\'s request', () => {
    const result = readSsoCallback(
      '?error=invalid_request&error_description=attributes+required%3A+%5Bemail%5D&state=test-state',
      { state: 'test-state', codeVerifier: 'test-verifier' }
    );

    expect(result).toEqual({ ok: false, error: 'Sign-in with SSO failed: attributes required: [email]' });
  });

  it('shows the provider error when the error redirect carries no state', () => {
    const result = readSsoCallback('?error_description=User+is+not+assigned&error=access_denied', {
      state: 'test-state',
      codeVerifier: 'test-verifier',
    });

    expect(result).toEqual({ ok: false, error: 'Sign-in with SSO failed: User is not assigned' });
  });

  it('does not show provider text from a response to a request this tab did not make', () => {
    const noPending = readSsoCallback('?error=access_denied&error_description=Call+this+number', null);
    const otherState = readSsoCallback('?error=access_denied&error_description=Call+this+number&state=other', {
      state: 'test-state',
      codeVerifier: 'test-verifier',
    });

    expect(noPending.ok).toBe(false);
    expect(otherState.ok).toBe(false);
    expect(JSON.stringify(noPending)).not.toContain('Call this number');
    expect(JSON.stringify(otherState)).not.toContain('Call this number');
  });

  it('sends the code verifier in the token request', () => {
    const body = buildTokenRequestBody({
      clientId: 'test-client',
      code: 'test-code',
      redirectUri: REDIRECT_URI,
      codeVerifier: 'test-verifier',
    });

    expect(Object.fromEntries(body)).toEqual({
      grant_type: 'authorization_code',
      client_id: 'test-client',
      code: 'test-code',
      redirect_uri: REDIRECT_URI,
      code_verifier: 'test-verifier',
    });
    expect(buildTokenUrl(DOMAIN)).toBe(`https://${DOMAIN}/oauth2/token`);
  });

  it('treats / and /login as the login page and other paths as not', () => {
    expect(isLoginPagePath('/')).toBe(true);
    expect(isLoginPagePath('/login')).toBe(true);
    expect(isLoginPagePath('/login/')).toBe(true);
    expect(isLoginPagePath('/campaign-planning')).toBe(false);
  });
});
