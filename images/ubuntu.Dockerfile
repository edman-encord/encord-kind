# Stands in for cord-backend's base image, projects/base-image/Dockerfile, which needs access to
# Encord's registry. Same packages, without the Ubuntu Pro security patches: local use only.
FROM ubuntu:24.04 AS runtime
RUN apt-get update \
    && apt-get install -y --no-install-recommends ca-certificates libmagic1 haproxy ffmpeg \
    && rm -rf /var/lib/apt/lists/*

FROM runtime AS build
RUN apt-get update \
    && apt-get install -y --no-install-recommends curl g++ git wget openssh-client \
    && rm -rf /var/lib/apt/lists/*
