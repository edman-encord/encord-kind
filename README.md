# encord-kind

Runs the Encord on-prem stack on a laptop, in a local [kind](https://kind.sigs.k8s.io/)
cluster, to test the on-prem Helm charts without a cloud account.

## This or Docker Compose?

`cord-backend/local-dev/` has a Docker Compose stack. Use that one to write code, and this one to
test what customers install.

|             | This repo                               | Docker Compose                       |
| ----------- | --------------------------------------- | ------------------------------------ |
| Runs        | The release's own charts and images     | The backend from your checkout       |
| Code change | About 90 seconds, to build and restart  | Seconds, the code is mounted         |
| Frontend    | Included                                | Run separately, from `cord-frontend` |
| Login       | Zitadel, at the version customers get   | WorkOS, as in SaaS                   |
| Use it for  | Charts, upgrades, on-prem login and SSO | Writing and debugging code           |

## Overview

```mermaid
flowchart LR
  browser([Browser]) -->|"https://*.encord.localtest.me"| gateway[Envoy Gateway]

  subgraph app[encord-app]
    frontend[Frontend]
    api[API and Celery]
    broker[Message broker]
  end

  subgraph dependencies[encord-app-dependencies]
    zitadel[Zitadel]
    rabbitmq[(RabbitMQ)]
  end

  subgraph backfills[encord-backfills]
    databases[("Postgres, ClickHouse, Redis")]
    storage[(Fake GCS)]
    oidc[Fake OIDC server]
    saml[Fake SAML server]
  end

  gateway -->|app| frontend
  gateway -->|api| api
  gateway -->|ws| broker
  gateway -->|auth| zitadel
  gateway -->|storage| storage
  gateway -->|oidc| oidc
  gateway -->|saml| saml

  api --> databases
  api --> rabbitmq
  broker --> rabbitmq
  zitadel --> databases
  zitadel --> oidc
```

The three groups are Helm charts. `encord-app` and `encord-app-dependencies` are Encord's own.
`encord-backfills` is ours, in `charts/`, and stands in for the databases and storage a customer
brings. This is how the setup compares:

| Piece        | Customer install                | Here                                            |
| ------------ | ------------------------------- | ----------------------------------------------- |
| Kubernetes   | EKS, AKS, GKE                   | kind, one node                                  |
| Ingress      | Cloud gateway or Envoy Gateway  | Envoy Gateway                                   |
| TLS          | Managed certificates            | Self-signed cert for `*.encord.localtest.me`    |
| Postgres     | RDS, Cloud SQL, Flexible Server | Postgres 18                                     |
| ClickHouse   | ClickHouse Cloud or self-hosted | ClickHouse 25.4                                 |
| Redis        | ElastiCache, Memorystore        | Redis 7                                         |
| File storage | S3, GCS, Azure Blob             | fake-gcs-server, and a fake Google token server |
| SSO          | Entra ID, Okta and others       | Dex for OIDC, SimpleSAMLphp for SAML            |

## Quick start

You need:

- `docker` with about 12 GB of memory, `kind`, `kubectl`, `helm`, `jq` and `openssl`
- the ID of a Replicated licence, such as a test customer's
- a checkout of `encord-on-prem-template`, and of `cord-backend` for `make images`

```bash
REPLICATED_LICENSE_ID=... make up # cluster and what a customer provides
make images                       # optional: native images for Apple silicon
make install                      # the Encord charts
make auth                         # login setup in Zitadel
make seed                         # first users and organisations
```

Trust the certificate (macOS). The app calls `api.` and `auth.` in the background, where the
browser shows no warning to click through:

```bash
security add-trusted-cert -r trustRoot -k ~/Library/Keychains/login.keychain-db .state/wildcard.crt
```

Then log in at https://app.encord.localtest.me as `demo@encord.localtest.me`, password
`Local-User-1!`.

`make down` deletes the cluster and its data. Every other command is safe to run again.

## Test unreleased code

Start from a running cluster, and point these at a `cord-backend` worktree. Uncommitted changes are
included.

```bash
branch=~/git/encord-team/cord-backend/<branch>

make images SOURCE=$branch             # its backend code
make install CHARTS=$branch/replicated # its Helm charts
```

Use either one, or both. Run `make images` again after each code change; it takes about 90 seconds.
Changes to the database schema also need `make install`, which runs the migrations.

To go back to the release, run `make images` and `make install` without them. That does not undo
migrations; for those, start over with `make down`.

- The frontend always comes from the release.
- With `CHARTS` alone, the images come from the release too.
- Pass the same `CHARTS` to `make auth`, or it puts the release's charts back.

## Test SSO logins

`make test-auth` runs the `zitadel-integration-tests` of `cord-backend` against the cluster, at the
release's commit. To try a login by hand, see [Logging in](#logging-in).

## Options

Pass these to `make`, for example `make install ENCORD_VERSION=2.74.0`, or `export` them to use the
same ones in every step.

| Variable                      | Used by                                  | Default                                          |
| ----------------------------- | ---------------------------------------- | ------------------------------------------------ |
| `ENCORD_VERSION`              | `images`, `install`, `auth`, `test-auth` | The release set in the `Makefile`                |
| `SOURCE`                      | `images`                                 | Empty: the release's code                        |
| `CHARTS`                      | `install`, `auth`                        | Empty: the release's charts                      |
| `SEED_EMAIL`, `SEED_PASSWORD` | `seed`                                   | `demo@encord.localtest.me`, `Local-User-1!`      |
| `BACKEND`                     | `images`, `test-auth`                    | `~/git/encord-team/cord-backend/master`          |
| `TEMPLATE`                    | `auth`, `seed`                           | `~/git/encord-team/encord-on-prem-template/main` |

`BACKEND` is only where to find the release's commit. To build your own code, use `SOURCE`.

For example, a cluster with a given release and your own first user:

```bash
export ENCORD_VERSION=2.74.0
export SEED_EMAIL=me@encord.localtest.me
export SEED_PASSWORD='My-Password-1!' # 12+ characters, upper, lower, digit and symbol

REPLICATED_LICENSE_ID=... make up
make images
make install
make auth
make seed
```

After changing `values/`, run `make install` again.

## Logging in

The password is `Local-User-1!` for everyone.

| User                             | Organisation   | Login    | Password checked by |
| -------------------------------- | -------------- | -------- | ------------------- |
| `demo@encord.localtest.me`       | `Encord-Local` | Password | Zitadel             |
| `alice@oidc.encord.localtest.me` | `Encord-OIDC`  | OIDC     | `fake-oidc-server`  |
| `bob@saml.encord.localtest.me`   | `Encord-SAML`  | SAML     | `fake-saml-server`  |

There are three organisations because each can only have one SSO provider. They play three
customers: one without SSO, one with OIDC and one with SAML. A real install usually has just one.
A fourth, `ACME SSO`, is only for `make test-auth`.

`demo` is an admin of all three, to be able to invite users to them, so it has to pick a workspace
after logging in. `Encord-Local` is the usual one. Alice and Bob join their organisation on
their first login. To test an invited user, invite them as `demo` before that.

Add users under `oidc` or `saml` in `charts/encord-backfills/values.yaml`, then run `make up`.

### Who trusts whom

Encord only trusts Zitadel. Zitadel trusts the login servers that `make auth` registers in it. The
two fake servers play the login systems of two different customers, and know nothing of each
other or of Encord.

```mermaid
flowchart LR
  encord[Encord] -->|trusts| zitadel[Zitadel]
  zitadel -->|"trusts, over OIDC"| oidc[Fake OIDC server]
  zitadel -->|"trusts, over SAML"| saml[Fake SAML server]
```

Encord picks the login from the domain of the email address. The organisation that owns the
domain names one of Zitadel's providers in its `SSO_PROVIDER_ID` preference. Without one, users
log in with a password.

### Password

```mermaid
sequenceDiagram
  actor browser as Browser
  participant app as Encord app
  participant zitadel as Zitadel

  browser->>app: Email
  app-->>browser: Use a password
  browser->>zitadel: Email and password<br/>(relayed through the app)
  zitadel-->>browser: One-time Zitadel code<br/>(relayed through the app)
  browser->>zitadel: Swap the code
  zitadel-->>browser: Zitadel token
  browser->>app: Requests with the token
```

### OIDC

```mermaid
sequenceDiagram
  actor browser as Browser
  participant app as Encord app
  participant zitadel as Zitadel
  participant oidc as Fake OIDC server

  browser->>app: Email
  app->>zitadel: Start a login with this provider
  zitadel-->>browser: Login page address<br/>(relayed through the app)
  browser->>oidc: Email and password
  oidc-->>zitadel: One-time code<br/>(redirect through the browser)
  zitadel->>oidc: Swap the code, with the client secret
  oidc-->>zitadel: Signed ID token: this is Alice
  zitadel-->>app: Intent ID and token<br/>(redirect through the browser)
  app->>zitadel: Who logged in with this intent?
  zitadel-->>app: Alice
  zitadel-->>browser: One-time Zitadel code<br/>(relayed through the app)
  Note over browser,zitadel: From here on as with a password
```

The browser never sees the ID token. Zitadel fetches it itself, so it must be able to reach the
login server.

An intent is Zitadel's record of one attempt to log in through another server. Its ID and token go
through the browser, but do not say who the user is. Encord has to ask Zitadel, so it never talks to
the customer's login server itself.

### SAML

```mermaid
sequenceDiagram
  actor browser as Browser
  participant app as Encord app
  participant zitadel as Zitadel
  participant saml as Fake SAML server

  browser->>app: Email
  app->>zitadel: Start a login with this provider
  zitadel-->>browser: Login page address, with a signed request<br/>(relayed through the app)
  browser->>saml: Signed request, email and password
  saml-->>zitadel: Signed XML assertion: this is Bob<br/>(form post through the browser)
  zitadel-->>app: Intent ID and token<br/>(redirect through the browser)
  Note over browser,zitadel: From here on as with OIDC
```

The browser carries the assertion, so Zitadel never contacts the login server during a login.

### OIDC and SAML compared

|                                   | OIDC                               | SAML                            |
| --------------------------------- | ---------------------------------- | ------------------------------- |
| Says who the user is              | ID token, signed JSON              | Assertion, signed XML           |
| Reaches Zitadel                   | Directly from the login server     | Through the browser             |
| Zitadel checks it with            | The server's published keys        | The certificate in its metadata |
| The login server knows Zitadel by | Client ID, secret and callback URL | Zitadel's metadata              |
| Set up in Zitadel with            | `idp_oidc`                         | `idp_saml`                      |

SAML needs an introduction in both directions. `make auth` gives Zitadel the server's metadata,
and then gives the server Zitadel's. With a real customer, their admin does the second half.

### How a login becomes a token

Every login ends the same way: Zitadel gives the browser a token, over standard OIDC. Zitadel
normally shows its own login page for that. Encord has its own, so the app does that page's job:

```mermaid
sequenceDiagram
  actor browser as Browser
  participant app as Encord app
  participant zitadel as Zitadel

  browser->>app: Hash of a new secret,<br/>with a password or an intent
  app->>zitadel: Start an OIDC login, with the hash
  zitadel-->>app: Login request ID
  app->>zitadel: Check the password or intent
  zitadel-->>app: Session
  app->>zitadel: Complete the login request<br/>with the session
  zitadel-->>browser: One-time code<br/>(relayed through the app)
  browser->>zitadel: The code and the secret
  zitadel-->>browser: Zitadel token
  browser->>app: Requests with the token
  app->>zitadel: Is this token valid?
  zitadel-->>app: Yes, it is Alice's
```

The code is useless without the secret, which only the browser has. The app never issues the token,
and never reads it: it asks Zitadel, and remembers the answer for 5 minutes.

| Step                          | Standard                                            |
| ----------------------------- | --------------------------------------------------- |
| One-time code, then token     | OIDC, authorization code flow (OAuth 2.0, RFC 6749) |
| The secret and its hash       | PKCE (RFC 7636)                                     |
| Asking if a token is valid    | Token introspection (RFC 7662)                      |
| Intents, sessions, completing | None, this is Zitadel's API for custom login pages  |

## Configuration

| File                                  | Contents                                                                  |
| ------------------------------------- | ------------------------------------------------------------------------- |
| `values/common.yaml`                  | Domain, databases and storage, for all three charts                       |
| `values/encord-app-dependencies.yaml` | Zitadel, RabbitMQ and Redis                                               |
| `values/encord-app.yaml`              | Scales the app down to fit a laptop, and points it at the local stand-ins |
| `.state/` (not in git)                | Generated credentials, the certificate and the downloaded charts          |

The passwords in `values/` are throwaway. Keep `.state/generated.yaml` as long as the cluster lives: data in Postgres is encrypted with its key.

## How it works

- **Hostnames.** `*.localtest.me` resolves to `127.0.0.1`, and kind publishes ports 80 and 443,
  so there is no `/etc/hosts` to edit. Inside the cluster, CoreDNS points the same names at the
  gateway, so pods and the browser use the same URLs.
- **Certificate.** The app pods get a CA bundle with our certificate in it, through
  `SSL_CERT_FILE` and `REQUESTS_CA_BUNDLE`.
- **File storage.** The charts support `aws`, `azure` and `gcp`, and only `gcp` lets us move the
  storage endpoint. So the app runs in `gcp` mode, with a made-up service account whose tokens
  come from `fake-gcp-token-server`.
- **Login.** `make auth` runs the OpenTofu files of `encord-on-prem-template`, without the part
  that needs EKS or AKS. It signs in as `iam-admin`, which Zitadel creates on its first start;
  customers create that user by hand.
- **Private addresses.** Zitadel refuses to call private addresses by default, which is where our SSO servers
  are, so `values/encord-app-dependencies.yaml` shortens its deny list. A customer whose SSO
  server is on a private network needs the same for OIDC.
- **Images.** They come through Replicated's proxy, with the licence ID as username and password.
  Encord only publishes them for amd64, which Apple silicon has to emulate, so `make images` builds
  them for arm64. Those lack the Ubuntu Pro security patches, so keep them local.

## Known gaps

- Zitadel has no mail server, so password resets and invitations send nothing.
- ml-inference is scaled to 0 to save memory, so AI-assisted labelling does not work.
- Index and Active are off, so `encord-index-active` and Kubeflow are not installed.
- Only GCP's storage API is emulated, not IAM or the others.
- The Replicated SDK is scaled to 0, because it needs a licence that only an install through
  Replicated injects.
