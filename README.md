# n8n-oidc

This project enables OpenID Connect (OIDC) authentication for [n8n](https://n8n.io/) without requiring an enterprise license. It uses n8n's external hooks system to inject OIDC support at runtime.

This is the [sequring](https://github.com/sequring) fork of [cweagans/n8n-oidc](https://github.com/cweagans/n8n-oidc)
by Cameron Eagans. It builds on upstream PR [#15](https://github.com/cweagans/n8n-oidc/pull/15)
(session cookie via n8n's `AuthService`) and adds n8n 3.x support, owner claiming on a fresh
instance, and CI that runs a real login round-trip against n8n images.

## Supported n8n versions

| n8n | Status |
|-----|--------|
| 3.5.0 | pinned in `docker-compose.yml`, tested in CI on every push/PR |
| 3.4.1 | tested in CI on every push/PR |
| 2.46.7 | tested in CI on every push/PR (last 2.x line before n8n changed the user tables handed to hooks) |
| `latest` | tested weekly; a failure opens an issue in this repo |

Versions outside this list may work, but `hooks.js` uses n8n internals that move between
minor releases: run `test/run.sh <version>` before you move your pin.

## Features

- Standard OIDC authorization code flow
- Automatic user provisioning (Just-In-Time)
- The first SSO login on a fresh instance claims the instance owner (n8n's own `OwnershipService.setupOwner`); later users become members
- Frontend customization to display an SSO login button
- Fallback to email/password login via `?showLogin=true`

## Requirements

- Docker and Docker Compose
- An OIDC provider (e.g., Keycloak, Authentik, [PocketID](https://pocket-id.org), Auth0, Okta)
- A configured OAuth2/OIDC client with your provider

## Setup

### 1. Configure your OIDC provider

Create an OAuth2/OIDC client application with your identity provider. Note the following values:

- **Client ID**
- **Client Secret**
- **Issuer URL** (e.g., `https://auth.example.com`)

Set the redirect URI to: `https://your-n8n-domain.com/auth/oidc/callback`

### 2. Set environment variables

Make sure the following environment variables are set:

```bash
EXTERNAL_HOOK_FILES=/path/to/hooks.js
OIDC_ISSUER_URL=https://auth.example.com
OIDC_CLIENT_ID=your-client-id
OIDC_CLIENT_SECRET=your-client-secret
OIDC_REDIRECT_URI=https://n8n.example.com/auth/oidc/callback
N8N_ADDITIONAL_NON_UI_ROUTES=auth
EXTERNAL_FRONTEND_HOOKS_URLS=/assets/oidc-frontend-hook.js
```

### 3. Restart n8n

Restart n8n to pick up the environment var changes + the new hooks.js.

## Environment Variables

### Required

| Variable | Description |
|----------|-------------|
| `OIDC_ISSUER_URL` | Your OIDC provider's issuer URL |
| `OIDC_CLIENT_ID` | OAuth2 client ID |
| `OIDC_CLIENT_SECRET` | OAuth2 client secret |
| `OIDC_REDIRECT_URI` | The URI that the identity provider will redirect back to. This must be the fully qualified URL with the path `/auth/oidc/callback` (e.g. `https://n8n.example.com/auth/oidc/callback`) |
| `N8N_ADDITIONAL_NON_UI_ROUTES` | This must be set to `auth` to ensure the OIDC URIs work (causes the frontend to not register routes for those paths) |
| `EXTERNAL_FRONTEND_HOOKS_URLS` | This must be set to `/assets/oidc-frontend-hook.js`, which is registered and handled by hooks.js |

### Optional

| Variable | Default | Description |
|----------|---------|-------------|
| `OIDC_SCOPES` | `openid email profile` | Space-separated list of OIDC scopes |

`N8N_ENCRYPTION_KEY` should be set explicitly (n8n needs it anyway when `~/.n8n` is not persistent);
the hook also derives its state-cookie signing secret from it. Behind a TLS-terminating proxy set
`N8N_PROTOCOL=https`, `N8N_HOST` and `N8N_PROXY_HOPS`.

## Callback path

The hook serves `GET /auth/oidc/login` and `GET /auth/oidc/callback`. Register exactly
`https://<your-n8n-host>/auth/oidc/callback` as the redirect URI (strict match) with your provider.

## Testing against an n8n version

`hooks.js` reaches into n8n's internals (the DI container and `AuthService`), and n8n moves those
between minor releases, so check a new version before you move your pin:

```bash
test/run.sh                 # the version pinned in docker-compose.yml
test/run.sh 3.5.0 latest    # any number of versions; needs podman or docker (ENGINE=docker)
```

It starts the real `docker.n8n.io/n8nio/n8n` image with the hook loaded, a fake OIDC provider and
a throwaway SQLite database, then checks that the login redirects, the callback issues a session
cookie, n8n accepts that cookie, the first user is the instance owner and the second a member, and
the frontend hook script is served. It touches no real identity provider.
`.github/workflows/test.yml` runs it in CI.

## Deploying on Kubernetes without secret mounts

Some PaaS layers (e.g. Kubero) render only plain env values into the pod spec. To keep the OIDC
client secret and `N8N_ENCRYPTION_KEY` out of that spec, run the stock n8n image with a small
bootstrap as the container command: it reads a Secret and a ConfigMap holding `hooks.js` through
the Kubernetes API with the pod's ServiceAccount (a Role limited to those two objects), exports the
Secret's keys as env, writes `hooks.js` to a writable path, then starts n8n in-process via
`/usr/local/lib/node_modules/n8n/bin/n8n start`. Pin the n8n image to a version from the table
above and the ConfigMap to a release tag of this repo.

## How It Works

The `hooks.js` file uses n8n's external hooks feature to:

1. Register custom routes for OIDC authentication:
   - `GET /auth/oidc/login` - Initiates the OIDC flow
   - `GET /auth/oidc/callback` - Handles the authorization code exchange

2. Inject a frontend script that replaces the default login form with an SSO button

3. Automatically create user accounts on first login, deriving name and email from OIDC claims

## Accessing the Standard Login Form

To bypass SSO and use email/password authentication, append `?showLogin=true` to the sign-in URL:

```
https://your-n8n-domain.com/signin?showLogin=true
```

## Troubleshooting

**OIDC login button doesn't appear**

- Check that all required environment variables are set
- Verify the hooks.js file is mounted correctly
- Check n8n logs for `[OIDC Hook]` messages

**"Missing state cookies" error**

- Ensure cookies are enabled in your browser
- Check that `N8N_PROTOCOL` matches your actual protocol (http/https)
- If behind a reverse proxy, ensure `N8N_TRUST_PROXY=true` is set

**User creation fails**

- Verify your OIDC provider returns an `email` claim
- Check that the email claim contains a valid email address

## License

MIT License. See [LICENSE.md](LICENSE.md) for details. Original work (c) 2025 Cameron Eagans.
