# encord-kind

A local [kind](https://kind.sigs.k8s.io/) cluster for testing the Encord on-prem Helm
charts (`cord-backend/replicated/`) without a cloud account for the cluster itself.

To run the app for development, use the Docker Compose stack in
`cord-backend/local-dev/` instead. This repo is for testing the charts.

## What it sets up

| Piece               | On a customer install           | Here                                             |
| ------------------- | ------------------------------- | ------------------------------------------------ |
| Kubernetes          | EKS, AKS, GKE                   | kind, one node                                   |
| Ingress             | Cloud gateway or Envoy Gateway  | Envoy Gateway, one shared Gateway on a NodePort  |
| Postgres            | RDS, Cloud SQL, Flexible Server | Postgres 18                                      |
| ClickHouse          | ClickHouse Cloud or self-hosted | ClickHouse 25.4                                  |
| Redis (`redisHost`) | ElastiCache, Memorystore        | Redis 7                                          |
| TLS                 | Managed certificates            | Self-signed wildcard for `*.encord.localtest.me` |
| File storage        | S3, GCS, Azure Blob             | fake-gcs-server                                  |

Everything below the Kubernetes row except the Envoy Gateway controller and the cert comes
from one Helm chart, `charts/encord-backfills`. It reads the domain, bucket and database
credentials from `values/common.yaml`, the same file as the Encord charts.

`*.localtest.me` resolves to `127.0.0.1`, so `https://app.encord.localtest.me` reaches
the cluster through the kind port mappings with no `/etc/hosts` changes.

## Usage

```bash
REPLICATED_LICENSE_ID=... make up                  # cluster and prerequisites
make images                                        # optional: native images for Apple silicon
make install                                       # the published release, as a customer does
make auth                                          # Zitadel's login setup
make seed                                          # first user and organisation
make install ENCORD_VERSION=2.74.0                 # another release
make install CHARTS=~/git/encord-team/cord-backend/<branch>/replicated # a branch's charts
make down
```

Then log in at https://app.encord.localtest.me as `demo@encord.localtest.me`, password
`Local-User-1!` (`SEED_EMAIL` and `SEED_PASSWORD` change them). The browser has to trust the
cert first, because the app calls `api.` and `auth.` in the background, where there is no
warning to click through:

```bash
security add-trusted-cert -r trustRoot -k ~/Library/Keychains/login.keychain-db .state/wildcard.crt
```

`make install` with other values or another version needs no new `make auth` or `make seed`.
`make auth` and `make seed` read `TEMPLATE`, an `encord-on-prem-template` worktree, by default
`~/git/encord-team/encord-on-prem-template/main`.

`make images` builds the release's `cord-api` and `cord-message-broker` for arm64, from the
commit it was built from, and puts the published frontend files on an arm64 web server. The
images keep the published names, so `make install` picks them up. Run it once per release and
per cluster. It reads `BACKEND`, a `cord-backend` checkout on any branch, by default
`~/git/encord-team/cord-backend/master`, and fetches the commit there if it is missing.

With `CHARTS`, the images still come from `ENCORD_VERSION`: the tags in the source charts are
old placeholders that the release build replaces.

Needs `kind`, `kubectl`, `helm`, `jq` and `openssl`, and about 12 GB of memory for Docker.
`values/encord-app.yaml` scales the chart defaults (about 75 GB of requests) down to
about 5 GB, with one api-server, no autoscaling and ml-inference at 0 replicas.

`REPLICATED_LICENSE_ID` is the ID of a Replicated licence (a test customer's). `make up`
turns it into the pull secret `encord-app-registry`, which every app chart expects for
`images.app.encord.com`. The proxy takes the licence ID as both username and password.

Inside the cluster, `make up` rewrites `*.encord.localtest.me` in CoreDNS to the Envoy
service, so pods reach `auth.encord.localtest.me` through the Gateway as a browser does.
Without it, the name resolves to 127.0.0.1, the pod itself.

## How the stand-ins fit

- **File storage.** The charts only take `aws`, `azure` or `gcp`, and only `gcp` has a movable
  endpoint, so the app runs in `gcp` mode against fake GCS. `scripts/generate-values.sh` makes
  up a service account key whose `token_uri` is the `fake-gcp-token-server` pod, because
  Google would refuse it a token.
- **TLS inside the cluster.** `values/encord-app.yaml` mounts a CA bundle (public CAs plus
  the wildcard cert) in the app pods and sets `SSL_CERT_FILE` / `REQUESTS_CA_BUNDLE`.
- **Zitadel's login setup.** `scripts/auth.sh` runs the template's OpenTofu files without
  the part that needs EKS or AKS, and writes `zitadel-creds` and `zitadel-frontend-client`
  with `kubectl`. It signs in as `iam-admin`, a service user Zitadel creates on its first start
  (see `values/encord-app-dependencies.yaml`); customers create theirs by hand. Its state is in
  `.state/auth/`, one directory per Zitadel instance.
- **Generated credentials** live in `.state/generated.yaml`. Keep it as long as the cluster:
  data in Postgres is encrypted with its key.

## Known gaps

- **Email.** Zitadel has no SMTP server, so password resets and invitations send nothing.
- **Architecture.** The app images are built for amd64 only, so on Apple silicon they run
  emulated, unless you run `make images`. `scripts/load-images.sh` loads the amd64 ones, because
  the node refuses to pull them itself. The arm64 ones lack the Ubuntu Pro security patches.
- **Replicated SDK** is scaled to 0, it gets no licence outside a Replicated install.
- **Other GCP APIs** (IAM and so on) are not emulated, only storage.
- **Index and Active** are off, so `encord-index-active` and Kubeflow are not installed.
