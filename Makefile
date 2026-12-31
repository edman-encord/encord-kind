# On-prem release to install. Its images are used with CHARTS too.
export ENCORD_VERSION ?= 2.74.0
# Empty: the published charts. Or a cord-backend worktree's replicated/ directory.
CHARTS ?=
# Code to build the backend images from. Empty: the release's commit. Or a cord-backend worktree,
# uncommitted changes included.
SOURCE ?=

# An encord-on-prem-template worktree, for its Zitadel setup and onboarding script.
TEMPLATE ?= $(HOME)/git/encord-team/encord-on-prem-template/main

# A cord-backend checkout, to build arm64 images from. It can be on any branch.
BACKEND ?= $(HOME)/git/encord-team/cord-backend/master

.PHONY: up images install auth seed test-auth down

# Cluster plus the prerequisites a customer provides.
up:
	./scripts/up.sh

# Optional, for Apple silicon: native arm64 images instead of emulated ones.
images:
	./scripts/build-images.sh $(BACKEND) $(SOURCE)

install:
	./scripts/install.sh $(CHARTS)

# Zitadel's login setup, then the app again to pick it up.
auth:
	./scripts/auth.sh $(TEMPLATE) $(CHARTS)

# First user and organisation.
seed:
	./scripts/seed.sh $(TEMPLATE)

# cord-backend's own login tests, against the cluster.
test-auth:
	./scripts/test-auth.sh $(BACKEND)

down:
	kind delete cluster --name encord
