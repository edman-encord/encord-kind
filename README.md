# encord-kind

Runs the Encord on-prem stack on a laptop, in a local [kind](https://kind.sigs.k8s.io/)
cluster, to test the on-prem Helm charts without a cloud account.

To develop the app itself, use the Docker Compose stack in `cord-backend/local-dev/` instead.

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
  end

  gateway -->|app| frontend
  gateway -->|api| api
  gateway -->|ws| broker
  gateway -->|auth| zitadel
  gateway -->|storage| storage

  api --> databases
  api --> rabbitmq
  broker --> rabbitmq
  zitadel --> databases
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
make seed                         # first user and organisation
```

Trust the certificate (macOS). The app calls `api.` and `auth.` in the background, where the
browser shows no warning to click through:

```bash
security add-trusted-cert -r trustRoot -k ~/Library/Keychains/login.keychain-db .state/wildcard.crt
```

Then log in at https://app.encord.localtest.me as `demo@encord.localtest.me`, password
`Local-User-1!`.

`make down` deletes the cluster and its data. Every other command is safe to run again.

## Options

Pass these to `make`, for example `make install ENCORD_VERSION=2.74.0`.

| Variable                      | Used by                     | Default                                          |
| ----------------------------- | --------------------------- | ------------------------------------------------ |
| `ENCORD_VERSION`              | `images`, `install`, `auth` | The release set in the `Makefile`                |
| `CHARTS`                      | `install`, `auth`           | Empty: the release's own charts                  |
| `BACKEND`                     | `images`                    | `~/git/encord-team/cord-backend/master`          |
| `TEMPLATE`                    | `auth`, `seed`              | `~/git/encord-team/encord-on-prem-template/main` |
| `SEED_EMAIL`, `SEED_PASSWORD` | `seed`                      | `demo@encord.localtest.me`, `Local-User-1!`      |

**Changing values or version.** Edit `values/` or set `ENCORD_VERSION`, then run `make install`
again. `make auth` and `make seed` are only needed once per cluster.

**Testing a branch's charts.** Point `CHARTS` at its `replicated/` directory:

```bash
make install CHARTS=~/git/encord-team/cord-backend/<branch>/replicated
```

The images still come from `ENCORD_VERSION`, because the tags in the source charts are old
placeholders that the release build replaces.

**Native images.** Encord publishes amd64 images only, which Apple silicon has to emulate.
`make images` builds the release's backend images for arm64 from its source commit, and puts
the published frontend files on an arm64 web server. Run it once per release and per cluster.
These images lack the Ubuntu Pro security patches, so keep them local.

## Configuration

| File                                  | Contents                                                                  |
| ------------------------------------- | ------------------------------------------------------------------------- |
| `values/common.yaml`                  | Domain, databases and storage, for all three charts                       |
| `values/encord-app-dependencies.yaml` | Zitadel, RabbitMQ and Redis                                               |
| `values/encord-app.yaml`              | Scales the app down to fit a laptop, and points it at the local stand-ins |
| `.state/` (not in git)                | Generated credentials, the certificate and the downloaded charts          |

The passwords in `values/` are throwaway. Keep `.state/generated.yaml` as long as the cluster:
data in Postgres is encrypted with its key.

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
- **Images.** They come through Replicated's proxy, with the licence ID as username and password.

## Known gaps

- Zitadel has no mail server, so password resets and invitations send nothing.
- ml-inference is scaled to 0 to save memory, so AI-assisted labelling does not work.
- Index and Active are off, so `encord-index-active` and Kubeflow are not installed.
- Only GCP's storage API is emulated, not IAM or the others.
- The Replicated SDK is scaled to 0, because it needs a licence that only an install through
  Replicated injects.
