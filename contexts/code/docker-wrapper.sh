#!/bin/sh
# `docker`: the real client while a Docker daemon runs here (ENABLE_DOCKER=1) or DOCKER_HOST names one,
# else Podman, which takes the same commands.
if [ -n "${DOCKER_HOST:-}" ] || [ -S /run/docker.sock ]; then exec /usr/bin/docker "$@"; fi
exec /usr/bin/podman "$@"
