import { resolveAgentUserId } from './agent-user-id';

describe('resolveAgentUserId', () => {
  it('uses the sign-in email of a password user', () => {
    expect(resolveAgentUserId({
      loginId: 'demo.user@example.com',
      email: 'demo.user@example.com',
      username: '1a2b3c4d-0000-4000-8000-000000000000',
    })).toBe('demo.user@example.com');
  });

  it('uses the ID token email of an SSO user, who has no sign-in details', () => {
    expect(resolveAgentUserId({
      loginId: undefined,
      email: 'sso.user@example.com',
      username: 'ExampleIdP_abc123',
    })).toBe('sso.user@example.com');
  });

  it('falls back to the username when no email is available', () => {
    expect(resolveAgentUserId({ loginId: '', email: '   ', username: 'ExampleIdP_abc123' }))
      .toBe('ExampleIdP_abc123');
  });

  it('gives anonymous when nothing identifies the user', () => {
    expect(resolveAgentUserId({})).toBe('anonymous');
    expect(resolveAgentUserId({ loginId: null, email: null, username: null })).toBe('anonymous');
  });
});
