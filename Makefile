CHARTS ?= $(HOME)/git/encord-team/cord-backend/master/replicated

.PHONY: up install down

# Cluster plus the prerequisites a customer provides.
up:
	./scripts/up.sh

# The Encord charts, from CHARTS (a cord-backend worktree's replicated/ directory).
install:
	./scripts/install-encord.sh $(CHARTS)

down:
	kind delete cluster --name encord
