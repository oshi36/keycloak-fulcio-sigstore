#!/usr/bin/env bash
# Builds the demo web app, pushes it to ttl.sh, gets an ID token from Keycloak, and
# signs the image keylessly against the self-hosted Fulcio. No Rekor upload - this
# demo skips the public transparency log entirely.

set -euo pipefail

# --- Install cosign automatically if it's not already available ---
if ! command -v cosign &> /dev/null; then
  echo "==> cosign not found — installing to ~/.local/bin (no sudo needed)"
  mkdir -p "${HOME}/.local/bin"
  curl -sL -o "${HOME}/.local/bin/cosign" \
    "https://github.com/sigstore/cosign/releases/latest/download/cosign-linux-amd64"
  chmod +x "${HOME}/.local/bin/cosign"
  export PATH="${HOME}/.local/bin:${PATH}"
  if ! command -v cosign &> /dev/null; then
    echo "cosign installed to ~/.local/bin but isn't on PATH for future sessions."
    echo "Add this to your ~/.bashrc (or equivalent) and reopen your terminal:"
    echo '  export PATH="$HOME/.local/bin:$PATH"'
  fi
  echo "    $(cosign version --short 2>/dev/null || echo installed)"
fi

TTL="1h"
IMAGE_SIGNED="ttl.sh/keycloakcon-demo-signed:${TTL}"
IMAGE_UNSIGNED="ttl.sh/keycloakcon-demo-unsigned:${TTL}"

KEYCLOAK_URL="http://localhost:8080"
REALM="sigstore-demo"
CLIENT_ID="cosign-cli"
USERNAME="developer"
PASSWORD="demo-pass"
EXPECTED_ISSUER="http://keycloak.keycloak.svc.cluster.local:8080/realms/${REALM}"

FULCIO_LOCAL_PORT="8443"
FULCIO_URL="http://localhost:${FULCIO_LOCAL_PORT}"

mkdir -p .demo-state

# --- Pin Keycloak's hostname unconditionally, before ever requesting a token.
# This is what keeps the iss claim matching what Fulcio trusts, regardless of
# whether Keycloak was reached via NodePort/localhost or in-cluster DNS. If it's
# already set to this value, `kubectl set env` is a no-op and the rollout wait
# returns immediately - so this is cheap to run every time. ---
echo "==> Ensuring Keycloak's hostname is pinned"
kubectl -n keycloak set env deployment/keycloak \
  KC_HOSTNAME="${EXPECTED_ISSUER%/realms/*}" \
  KC_HOSTNAME_STRICT=false
kubectl -n keycloak rollout status deployment/keycloak --timeout=300s

# --- Port-forward Fulcio automatically ---
echo "==> Finding Fulcio's service and starting a port-forward"
FULCIO_SVC=$(kubectl get svc -n fulcio-system -o jsonpath='{.items[0].metadata.name}' 2>/dev/null || true)
if [[ -z "${FULCIO_SVC}" ]]; then
  echo "Could not find a service in fulcio-system. Is the cluster up? Run:"
  echo "  kubectl get svc -n fulcio-system"
  exit 1
fi
echo "    using service: fulcio-system/${FULCIO_SVC}"

pkill -f "port-forward.*${FULCIO_LOCAL_PORT}:80" 2>/dev/null || true
kubectl -n fulcio-system port-forward "svc/${FULCIO_SVC}" "${FULCIO_LOCAL_PORT}:80" \
  > .demo-state/fulcio-portforward.log 2>&1 &
FULCIO_PF_PID=$!
trap 'kill ${FULCIO_PF_PID} 2>/dev/null || true' EXIT

echo "    waiting for the port-forward to be ready..."
for i in $(seq 1 15); do
  if curl -s -o /dev/null "${FULCIO_URL}"; then
    break
  fi
  sleep 1
  if [[ "$i" == 15 ]]; then
    echo "Fulcio port-forward never became reachable. Log:"
    cat .demo-state/fulcio-portforward.log
    exit 1
  fi
done
echo "    Fulcio reachable at ${FULCIO_URL}"

# --- Fetch Fulcio's root cert FRESH, every run ---
# Fulcio's self-signed root (fileca mode) regenerates on pod restart since it isn't
# persisted anywhere. A cert captured once during initial setup goes stale the
# moment Fulcio restarts, and a stale root causes "leaf certificate verification
# failed" even though everything else is correct - confirmed the hard way. Fetching
# it fresh from Fulcio's own /api/v1/rootCert endpoint here guarantees it always
# matches whatever Fulcio is actually using right now.
FULCIO_ROOT=".demo-state/fulcio-root.pem"
echo "==> Fetching Fulcio's current root cert (fresh, not cached)"
curl -s "${FULCIO_URL}/api/v1/rootCert" -o "${FULCIO_ROOT}"
if [[ ! -s "${FULCIO_ROOT}" ]]; then
  echo "Failed to fetch Fulcio's root cert from ${FULCIO_URL}/api/v1/rootCert"
  exit 1
fi

# --- Build and push the demo app ---
echo "==> Building the demo app image"
docker build -t "${IMAGE_SIGNED}" -t "${IMAGE_UNSIGNED}" ./app
docker push "${IMAGE_SIGNED}"
docker push "${IMAGE_UNSIGNED}"
echo "    (both tags point at the same image — only :signed will get a cosign signature)"

# --- Get a Keycloak token ---
echo "==> Requesting ID token from Keycloak (developer)"
KC_RAW_RESPONSE=$(curl -s -w '\n%{http_code}' -X POST \
  "${KEYCLOAK_URL}/realms/${REALM}/protocol/openid-connect/token" \
  -d "client_id=${CLIENT_ID}" \
  -d "grant_type=password" \
  -d "username=${USERNAME}" \
  -d "password=${PASSWORD}" \
  -d "scope=openid email")
KC_HTTP_CODE=$(echo "${KC_RAW_RESPONSE}" | tail -1)
KC_BODY=$(echo "${KC_RAW_RESPONSE}" | sed '$d')

if [[ "${KC_HTTP_CODE}" != "200" ]]; then
  echo "Keycloak token request failed — HTTP ${KC_HTTP_CODE}"
  echo "${KC_BODY}" | jq . 2>/dev/null || echo "${KC_BODY}"
  exit 1
fi

ID_TOKEN=$(echo "${KC_BODY}" | jq -r '.id_token')
if [[ -z "${ID_TOKEN}" || "${ID_TOKEN}" == "null" ]]; then
  echo "Keycloak returned HTTP 200 but no id_token:"
  echo "${KC_BODY}" | jq .
  exit 1
fi

echo "==> Token claims (decoded, for the recording to show):"
echo "${ID_TOKEN}" | cut -d '.' -f2 | base64 -d 2>/dev/null | jq '{iss, email, aud}'

ACTUAL_ISSUER=$(echo "${ID_TOKEN}" | cut -d '.' -f2 | base64 -d 2>/dev/null | jq -r '.iss')
if [[ "${ACTUAL_ISSUER}" != "${EXPECTED_ISSUER}" ]]; then
  echo "!! Issuer still doesn't match after pinning the hostname — needs a human look."
  echo "   Expected: ${EXPECTED_ISSUER}"
  echo "   Got:      ${ACTUAL_ISSUER}"
  exit 1
fi

# --- Sign ---
echo "==> Signing ${IMAGE_SIGNED} keylessly, identity token from Keycloak (no Rekor upload)"

SIGNING_CONFIG=".demo-state/signing-config.json"
TRUSTED_ROOT=".demo-state/trusted-root.json"

cosign signing-config create \
  --fulcio="url=${FULCIO_URL},api-version=1,start-time=$(date -u +%Y-%m-%dT%H:%M:%SZ),operator=sigstore-demo" \
  --output-file "${SIGNING_CONFIG}"

cosign trusted-root create \
  --fulcio="url=${FULCIO_URL},certificate-chain=${FULCIO_ROOT}" \
  --out "${TRUSTED_ROOT}"

cosign sign \
  --signing-config "${SIGNING_CONFIG}" \
  --trusted-root "${TRUSTED_ROOT}" \
  --new-bundle-format \
  --identity-token="${ID_TOKEN}" \
  --yes \
  "${IMAGE_SIGNED}"

echo "${IMAGE_SIGNED}" > /tmp/last-signed-image.txt
echo "${IMAGE_UNSIGNED}" > /tmp/last-unsigned-image.txt
echo ""
echo "==> Done. ${IMAGE_SIGNED} is signed; ${IMAGE_UNSIGNED} deliberately is not."
echo "Next: ./04-verify.sh"