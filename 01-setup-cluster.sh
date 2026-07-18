#!/usr/bin/env bash
# Brings up everything the demo needs:
#   - a kind cluster
#   - Keycloak (official quay.io image, dev mode, in-memory DB)
#   - Fulcio ONLY, standalone sigstore/fulcio chart (not the scaffold umbrella chart -
#     it hardcodes its own OIDC issuer for internal testing with no override available;
#     see fulcio-values.yaml). No Rekor/CTLog/Trillian/MySQL either - none of those
#     are needed to demonstrate identity-bound signing, and they were the source of
#     every memory problem earlier tonight.
#
# Run this ~10 min before recording, not during it. See DEMO_SCRIPT.md.

set -euo pipefail

CLUSTER_NAME="keycloak-sigstore-demo"

echo "==> Creating kind cluster: ${CLUSTER_NAME}"
cat <<EOF | kind create cluster --name "${CLUSTER_NAME}" --config -
kind: Cluster
apiVersion: kind.x-k8s.io/v1alpha4
nodes:
  - role: control-plane
    extraPortMappings:
      - containerPort: 30080   # Keycloak
        hostPort: 8080
      - containerPort: 30081   # demo app
        hostPort: 8081
EOF

echo "==> Deploying Keycloak (official image, dev mode, realm auto-imported on boot)"
kubectl create namespace keycloak --dry-run=client -o yaml | kubectl apply -f -
kubectl -n keycloak create configmap keycloak-realm-config \
  --from-file=sigstore-demo-realm.json=keycloak-realm-sigstore-demo.json \
  --dry-run=client -o yaml | kubectl apply -f -

cat <<'EOF' | kubectl apply -f -
apiVersion: apps/v1
kind: Deployment
metadata:
  name: keycloak
  namespace: keycloak
spec:
  replicas: 1
  selector:
    matchLabels: { app: keycloak }
  template:
    metadata:
      labels: { app: keycloak }
    spec:
      containers:
        - name: keycloak
          image: quay.io/keycloak/keycloak:latest
          args: ["start-dev", "--import-realm"]
          env:
            - name: KC_BOOTSTRAP_ADMIN_USERNAME
              value: "admin"
            - name: KC_BOOTSTRAP_ADMIN_PASSWORD
              value: "admin"
            - name: KC_HOSTNAME
              value: "http://keycloak.keycloak.svc.cluster.local:8080"
            - name: KC_HOSTNAME_STRICT
              value: "false"
          ports:
            - containerPort: 8080
          readinessProbe:
            httpGet: { path: /realms/master, port: 8080 }
            initialDelaySeconds: 20
            periodSeconds: 5
          volumeMounts:
            - name: realm-config
              mountPath: /opt/keycloak/data/import
      volumes:
        - name: realm-config
          configMap:
            name: keycloak-realm-config
---
apiVersion: v1
kind: Service
metadata:
  name: keycloak
  namespace: keycloak
spec:
  type: NodePort
  selector: { app: keycloak }
  ports:
    - port: 8080
      targetPort: 8080
      nodePort: 30080
EOF

echo "==> Waiting for Keycloak to be ready"
kubectl -n keycloak rollout status deployment/keycloak --timeout=300s

echo "==> Ensuring the developer user is fully set up (required actions, profile fields)"


ADMIN_TOKEN=$(curl -s -X POST http://localhost:8080/realms/master/protocol/openid-connect/token \
  -d "client_id=admin-cli" -d "username=admin" -d "password=admin" -d "grant_type=password" \
  | jq -r '.access_token')

DEV_USER_ID=$(curl -s "http://localhost:8080/admin/realms/sigstore-demo/users?username=developer" \
  -H "Authorization: Bearer ${ADMIN_TOKEN}" | jq -r '.[0].id')

if [[ -n "${DEV_USER_ID}" && "${DEV_USER_ID}" != "null" ]]; then
  curl -s -X PUT "http://localhost:8080/admin/realms/sigstore-demo/users/${DEV_USER_ID}" \
    -H "Authorization: Bearer ${ADMIN_TOKEN}" \
    -H "Content-Type: application/json" \
    -d '{"requiredActions": [], "emailVerified": true, "enabled": true, "firstName": "Demo", "lastName": "Developer"}' > /dev/null
  echo "    done"
else
  echo "    !! couldn't find the developer user - check the realm import succeeded:"
  echo "       kubectl -n keycloak logs deployment/keycloak | grep -i realm"
fi

echo "==> Installing Fulcio (standalone chart, not the scaffold umbrella - see"
echo "    fulcio-values.yaml for why)"
helm repo add sigstore https://sigstore.github.io/helm-charts --force-update
helm install fulcio sigstore/fulcio \
  --namespace fulcio-system --create-namespace \
  -f 02-fulcio-values.yaml \
  --wait --timeout 5m

mkdir -p .demo-state
# Note: Fulcio's root cert is NOT extracted here anymore. fileca mode regenerates an
# ephemeral, unpersisted CA on every pod restart, so a cert captured once at setup
# time can go stale silently. 03-build-sign.sh fetches it fresh from Fulcio's own
# /api/v1/rootCert endpoint immediately before every sign instead.

echo ""
echo "==> Cluster is up."
echo "    Keycloak admin console: http://localhost:8080  (admin/admin)"
echo "    Realm: sigstore-demo   Client: cosign-cli   Demo user: developer / demo-pass"
echo "    Fulcio: port-forwarded automatically by 03-build-sign.sh - no manual step needed"
echo ""
echo "Next: ./03-build-sign.sh"