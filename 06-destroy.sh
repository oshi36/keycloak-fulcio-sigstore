#!/usr/bin/env bash
# Tears the whole demo back down: kind cluster and the small temp files the other
# scripts wrote. Safe to re-run. (Images on ttl.sh expire on their own — nothing to
# clean up there.)

set -euo pipefail

CLUSTER_NAME="keycloak-sigstore-demo"

echo "==> Deleting kind cluster: ${CLUSTER_NAME}"
kind delete cluster --name "${CLUSTER_NAME}" || true

echo "==> Removing local demo images"
docker rmi -f ttl.sh/keycloakcon-demo-signed:1h ttl.sh/keycloakcon-demo-unsigned:1h 2>/dev/null || true

echo "==> Cleaning up temp files"
rm -f /tmp/last-signed-image.txt /tmp/last-unsigned-image.txt

echo "==> Done. Everything from this demo has been removed."