import type { AuthUser } from 'aws-amplify/auth';
import { withLoginId } from './signed-in-user';

// Users in the shape Amplify's getCurrentUser returns, made fresh for each test.
function passwordUser(): AuthUser {
  return {
    username: '1a2b3c4d-5e6f-4a7b-8c9d-0e1f2a3b4c5d',
    userId: '1a2b3c4d-5e6f-4a7b-8c9d-0e1f2a3b4c5d',
    signInDetails: { loginId: 'person@example.com', authFlowType: 'USER_SRP_AUTH' },
  };
}

function ssoUser(): AuthUser {
  return {
    username: 'exampleidp_person',
    userId: '9f8e7d6c-5b4a-4c3d-8e2f-1a0b9c8d7e6f',
  };
}

describe('withLoginId', () => {
  it('returns a password user unchanged', () => {
    const user = passwordUser();

    expect(withLoginId(user, { email: 'other.person@example.com' })).toBe(user);
    expect(user.signInDetails?.loginId).toBe('person@example.com');
  });

  it('gives an SSO user the email from the ID token', () => {
    const user = ssoUser();

    const signedIn = withLoginId(user, { email: 'person@example.com', 'cognito:username': 'exampleidp_person' });

    expect(signedIn?.signInDetails?.loginId).toBe('person@example.com');
    expect(signedIn?.username).toBe('exampleidp_person');
    expect(user.signInDetails).toBeUndefined();
  });

  it('falls back to the username when the ID token has no email', () => {
    expect(withLoginId(ssoUser(), { 'cognito:username': 'exampleidp_person' })?.signInDetails?.loginId)
      .toBe('exampleidp_person');
    expect(withLoginId(ssoUser(), null)?.signInDetails?.loginId).toBe('exampleidp_person');

    const nameless: AuthUser = { ...ssoUser(), username: '' };
    expect(withLoginId(nameless, {})).toBe(nameless);
  });

  it('ignores an email claim that is not a string', () => {
    expect(withLoginId(ssoUser(), { email: 42 })?.signInDetails?.loginId).toBe('exampleidp_person');
    expect(withLoginId(ssoUser(), { email: ['person@example.com'] })?.signInDetails?.loginId)
      .toBe('exampleidp_person');
  });

  it('keeps a missing user missing', () => {
    expect(withLoginId(null, { email: 'person@example.com' })).toBeNull();
    expect(withLoginId(undefined, { email: 'person@example.com' })).toBeNull();
  });
});
