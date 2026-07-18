#!/usr/bin/env bash
# Verifies a signature was produced by a specific Keycloak identity, using the new
# bundle format (matching how 03-build-sign.sh signs) and the same trusted-root file
# generated during signing — no Rekor/TUF lookup needed.

set -euo pipefail

ISSUER="http://keycloak.keycloak.svc.cluster.local:8080/realms/sigstore-demo"
IDENTITY="developer@sigstore-demo.local"
TRUSTED_ROOT=".demo-state/trusted-root.json"
IMAGE="${1:-$(cat /tmp/last-signed-image.txt 2>/dev/null)}"

if [[ -z "${IMAGE}" ]]; then
  echo "Usage: ./04-verify.sh <image-ref>   (or run 03-build-sign.sh first)"
  exit 1
fi

if [[ ! -f "${TRUSTED_ROOT}" ]]; then
  echo "Trusted root not found at ${TRUSTED_ROOT} — run 03-build-sign.sh first"
  echo "(it generates this file as part of signing, using Fulcio's current root cert)."
  exit 1
fi

echo "==> Verifying ${IMAGE}"
echo "    expected issuer:   ${ISSUER}"
echo "    expected identity: ${IDENTITY}"
echo "    (new bundle format, offline against the trusted-root from the last sign —"
echo "     no Rekor, no TUF)"
echo ""

cosign verify \
  --new-bundle-format \
  --trusted-root="${TRUSTED_ROOT}" \
  --certificate-oidc-issuer="${ISSUER}" \
  --certificate-identity="${IDENTITY}" \
  --insecure-ignore-tlog=true \
  --insecure-ignore-sct=true \
  "${IMAGE}" | jq .

echo ""
echo "==> Demo point: try verifying with the WRONG identity to show it fails closed"
echo "    cosign verify --new-bundle-format --trusted-root=${TRUSTED_ROOT} \\"
echo "      --certificate-oidc-issuer=${ISSUER} \\"
echo "      --certificate-identity=someone-else@sigstore-demo.local \\"
echo "      --insecure-ignore-tlog=true --insecure-ignore-sct=true ${IMAGE}"