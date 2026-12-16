# SSO Setup Guide

The demo UI signs users in with a Cognito email and password. It can also offer **sign-in with SSO** through any OpenID Connect (OIDC) identity provider, such as Okta, Microsoft Entra ID or Ping. The deploy script turns SSO on from a few settings, and the login page then shows an SSO button above the email form.

## How it works

With SSO on, the core stack (`<stack-prefix>-infrastructure-core`) holds the whole setup:

- **An OIDC identity provider** in the Cognito user pool, built from the provider's issuer URL, client ID and client secret. Cognito reads the provider's endpoints from the issuer's discovery document, takes the user's email from the `email` claim and the username from `sub`.
- **A hosted UI domain**, `<stack-prefix>-<unique-id>.auth.<region>.amazoncognito.com`. When the user pool already has a domain (the optional Quick MCP Gateway phase creates one), the stack uses that domain instead of creating a second one.
- **The app client settings**: the provider listed next to `COGNITO`, the site's CloudFront URL and `localhost:4200` (with and without the trailing slash) as callback and logout URLs, and the authorization code flow.

The client secret stays in AWS Secrets Manager. CloudFormation reads it at deploy time through a dynamic reference, and the deploy script only checks that the secret exists.

The UI configuration phase (Phase 11) writes the stack's SSO outputs into `aws-config.json`. The login page shows the SSO button only when that file has an `sso` block, so the button follows the stack.

The browser uses the authorization code flow with PKCE and a `state` value:

```mermaid
sequenceDiagram
  participant B as Browser
  participant L as Login page
  participant H as Cognito hosted UI
  participant P as Identity provider
  participant I as Cognito identity pool
  B->>L: Click the SSO button
  L->>L: Create a state and a PKCE verifier, keep them in sessionStorage
  L->>H: Redirect to /oauth2/authorize with identity_provider, state and code_challenge
  H->>P: Redirect to the provider's sign-in
  P-->>H: Return to /oauth2/idpresponse
  H-->>B: Redirect to the site with a code and the state
  B->>L: Load the site
  L->>L: Check the state against sessionStorage
  L->>H: POST /oauth2/token with the code and the code_verifier
  H-->>L: ID, access and refresh tokens
  L->>B: Store the tokens for Amplify and reload
  B->>I: Exchange the ID token for AuthenticatedRole credentials
```

<!-- Text fallback: The login page creates a random state and a PKCE code verifier, keeps both in sessionStorage, and redirects the browser to the hosted UI authorize endpoint with the provider name, the state and the S256 code challenge. The hosted UI forwards to the identity provider, which returns to Cognito's idpresponse endpoint, and Cognito redirects the browser to the site with an authorization code and the state. The login page checks the state, exchanges the code and the code verifier at the token endpoint, stores the tokens under Amplify's keys and reloads. Amplify then gets AuthenticatedRole credentials from the identity pool with the ID token. -->

## Who can sign in

Cognito creates a user the first time someone signs in through the provider. Self sign-up stays off. Every SSO user gets the same browser role as the demo user (`AuthenticatedRole`, through the identity pool), so **the provider's access policy decides who can sign in**: assign only the people who should use the demo to the client you register in the provider.

## Settings

| Flag | Environment variable | Default | Purpose |
| --- | --- | --- | --- |
| `--sso-provider NAME` | `SSO_PROVIDER` | none | Name the identity provider is registered under in the user pool, 2 to 32 letters, digits and hyphens. The SSO button sends it as `identity_provider` |
| `--sso-issuer URL` | `SSO_ISSUER_URL` | none | The provider's OIDC issuer URL, the `issuer` value of `<issuer>/.well-known/openid-configuration` |
| `--sso-client-id ID` | `SSO_CLIENT_ID` | none | Client ID of the client registered in the provider |
| `--sso-client-secret-name NAME` | `SSO_CLIENT_SECRET_NAME` | none | Name or ARN of the Secrets Manager secret that holds the client secret as a plain string, in the stack's region |
| `--sso-scopes SCOPES` | `SSO_SCOPES` | `openid email profile` | Scopes Cognito requests from the provider |
| `--sso-label LABEL` | `SSO_LABEL` | `Sign in with SSO` | Text of the SSO button |
| `--disable-sso` | `SSO_DISABLE=true` | off | Removes the identity provider and the SSO button |
| `--sso-only` | `SSO_ONLY=true` | off | Updates only the core stack, whose other parameters keep their values, then rebuilds and uploads the UI. Phases 3 to 10, 12 and 13 do not run |

SSO turns on when `--sso-provider`, `--sso-issuer`, `--sso-client-id` and `--sso-client-secret-name` are given together. Giving only some of them stops the deploy with the names of the missing ones. A later deploy without them keeps the stack's SSO settings, and a `--resume-at` run past Phase 2 does not change the core stack at all.

## Set up SSO

Set these once in your shell; every command below uses them:

```bash
PREFIX=<stack-prefix>                       # the --stack-prefix of the deployment
REGION=<region>                             # for example us-east-1
PROFILE=<aws-profile>                       # AWS CLI profile for the account
IDP_NAME=<provider-name>                    # for example ExampleIdP
ISSUER_URL=<issuer-url>                     # for example https://idp.example.com
CLIENT_ID=<client-id>                       # from step 2
SECRET_NAME="${PREFIX}-sso-client-secret"   # Secrets Manager secret for the client secret
```

### Step 1: Deploy and note the redirect URI

Deploy the stack as usual (see [Deployment Steps](../README.md#deployment-steps)), or use a stack that is already deployed. After the core stack (Phase 2), and again in the final summary, the deploy prints the values the provider needs:

```text
[INFO] SSO SETUP (values for the identity provider's client registration):
[INFO]   User pool ID:     us-east-1_EXAMPLE
[INFO]   Hosted UI domain: example-abc123.auth.us-east-1.amazoncognito.com (free; the stack creates it when SSO is turned on)
[INFO]   Redirect URI:     https://example-abc123.auth.us-east-1.amazoncognito.com/oauth2/idpresponse
[INFO]   SSO:              off (docs/SSO_SETUP_GUIDE.md turns it on)
```

The redirect URI is `https://<hosted UI domain>/oauth2/idpresponse`. When the user pool already has a domain, the block shows that domain, and SSO uses it.

### Step 2: Register a client in the identity provider

In the provider's admin console, create an OIDC client with these settings:

| Setting | Value |
| --- | --- |
| Client type | Web application with a client secret (confidential client) |
| Grant type | Authorization code |
| Sign-in redirect URI | The redirect URI from step 1, exactly |
| Scopes | `openid email profile`, or the scopes you pass to `--sso-scopes` |
| Claims | The user's `email`. The user pool requires an email for every user |
| Assignments | The users or groups who may use the demo |

Note the client ID (set `CLIENT_ID`), the client secret (step 3) and the issuer URL (set `ISSUER_URL`).

### Step 3: Store the client secret in Secrets Manager

```bash
read -rs SSO_CLIENT_SECRET   # paste the client secret, then press Enter; nothing is shown
printf '%s' "$SSO_CLIENT_SECRET" | aws secretsmanager create-secret \
  --name "$SECRET_NAME" \
  --secret-string file:///dev/stdin \
  --region "$REGION" --profile "$PROFILE"
unset SSO_CLIENT_SECRET
```

`read -rs` keeps the value out of the shell history, and `printf`, a shell builtin, passes it to the AWS CLI on standard input rather than on the command line. The secret holds the plain client secret, not JSON.

### Step 4: Turn SSO on

```bash
./scripts/deploy-ecosystem.sh --sso-only \
  --stack-prefix "$PREFIX" --region "$REGION" --profile "$PROFILE" \
  --sso-provider "$IDP_NAME" \
  --sso-issuer "$ISSUER_URL" \
  --sso-client-id "$CLIENT_ID" \
  --sso-client-secret-name "$SECRET_NAME"
```

The run checks that the secret exists, asks for confirmation (add `--non-interactive` to skip the question), updates only the core stack, and then regenerates, rebuilds and uploads the UI. It ends with the SSO setup block, now showing `SSO: on`.

The same `--sso-*` flags also work on a full deploy, for example when you already know the redirect URI of a stack you are redeploying.

### Step 5: Verify

```bash
USER_POOL_ID=$(aws cloudformation describe-stacks --stack-name "${PREFIX}-infrastructure-core" \
  --query "Stacks[0].Outputs[?OutputKey=='UserPoolId'].OutputValue" --output text \
  --region "$REGION" --profile "$PROFILE")

# The provider, without its details: Cognito returns the client secret among them.
aws cognito-idp describe-identity-provider \
  --user-pool-id "$USER_POOL_ID" --provider-name "$IDP_NAME" \
  --query 'IdentityProvider.{Name:ProviderName,Type:ProviderType,Issuer:ProviderDetails.oidc_issuer}' \
  --region "$REGION" --profile "$PROFILE"

# The SSO outputs the UI configuration reads.
aws cloudformation describe-stacks --stack-name "${PREFIX}-infrastructure-core" \
  --query "Stacks[0].Outputs[?OutputKey=='HostedUiDomain' || OutputKey=='SsoProviderName' || OutputKey=='SsoRedirectUri' || OutputKey=='UIUrl'].[OutputKey,OutputValue]" \
  --output table --region "$REGION" --profile "$PROFILE"
```

Then open the `UIUrl` address, choose the SSO button and sign in at the provider. The app opens with your email in the top bar, and agent calls carry that email as the user ID. The demo user's email and password sign-in keeps working.

## Change or turn off SSO

- **Keep it**: later deploys keep SSO without any SSO flag.
- **Change the button text or the scopes**: `./scripts/deploy-ecosystem.sh --sso-only --stack-prefix "$PREFIX" --region "$REGION" --profile "$PROFILE" --sso-label "Sign in with Example"` (or `--sso-scopes "openid email"`).
- **Change the provider, the client or the secret**: run step 4 again with all four settings.
- **Rotate the client secret**: CloudFormation reads the secret when the identity provider resource changes, so a new value stored under the same name is not picked up. Store the new value under a new secret name (step 3) and run step 4 with that name.
- **Turn SSO off**:

  ```bash
  ./scripts/deploy-ecosystem.sh --sso-only --disable-sso \
    --stack-prefix "$PREFIX" --region "$REGION" --profile "$PROFILE"
  ```

  The stack removes the identity provider, and the hosted UI domain when the stack created it. A domain the user pool had before SSO stays. The UI is rebuilt without the button. The Quick MCP Gateway (Phase 13) also signs its clients in through the user pool's domain; when it is deployed and the stack created that domain, run `--resume-at 13 --deploy-quick-gateway` afterwards so that the gateway creates the domain again.

## Move a provider registered by hand

The stack registers its own identity provider under the `--sso-provider` name, and a user pool holds one provider per name. Delete a provider you registered by hand before step 4:

```bash
USER_POOL_ID=$(aws cloudformation describe-stacks --stack-name "${PREFIX}-infrastructure-core" \
  --query "Stacks[0].Outputs[?OutputKey=='UserPoolId'].OutputValue" --output text \
  --region "$REGION" --profile "$PROFILE")

aws cognito-idp delete-identity-provider \
  --user-pool-id "$USER_POOL_ID" --provider-name <name-registered-by-hand> \
  --region "$REGION" --profile "$PROFILE"
```

SSO is unavailable from this command until step 4 finishes. A hosted UI domain you created by hand stays, and the stack uses it. The stack also sets the app client's identity providers, callback URLs and logout URLs, so values added to the app client by hand are replaced.

## Troubleshooting

| Symptom | Cause and fix |
| --- | --- |
| The provider shows `redirect_mismatch` or an invalid redirect URI | The redirect URI registered in the provider differs from the one in the SSO setup block. Register `https://<hosted UI domain>/oauth2/idpresponse` exactly |
| The login page shows `Sign-in with SSO failed:` and a message about the required `email` attribute | The provider sent no `email` claim. Add the email claim or the `email` scope to the client in the provider, and check that the user has an email address |
| The deploy stops with `Secrets Manager secret '<name>' was not found in <region>` | Store the secret (step 3) in the stack's region, or pass the right name or ARN to `--sso-client-secret-name` |
| No SSO button on the login page | `aws-config.json` has no `sso` block: SSO is off in the stack, or the UI was not rebuilt. Run step 4, which rebuilds the UI, then reload the page with the cache bypassed |
| The core stack update fails because a provider with that name exists | A provider registered by hand has the same name. See [Move a provider registered by hand](#move-a-provider-registered-by-hand) |
| The core stack update fails on the hosted UI domain | The SSO setup block says why: the name is taken by another user pool, or it contains `aws`, `amazon` or `cognito`, which Cognito does not accept in a domain prefix. Create a domain with another name on the user pool (`aws cognito-idp create-user-pool-domain`); the next run uses it |
| The login page shows `The SSO response did not match the sign-in request` | The sign-in started in another tab, or the browser cleared sessionStorage. Start again from the SSO button, in one tab |
