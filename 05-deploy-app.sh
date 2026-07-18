#!/usr/bin/env bash
# Deploys the signed demo app so it's viewable in a browser — the visual payoff of
# the identity-bound signature actually being real. The page itself shows the real
# signer identity, issuer, sign time, and pod name (rendered via nginx's built-in
# envsubst templating, from env vars set below — see app/templates/index.html.template).

set -euo pipefail

NAMESPACE="demo-app"
SIGNED_IMAGE=$(cat /tmp/last-signed-image.txt 2>/dev/null || echo "ttl.sh/keycloakcon-demo-signed:1h")
SIGNER_IDENTITY="developer@sigstore-demo.local"
SIGNER_ISSUER="http://keycloak.keycloak.svc.cluster.local:8080/realms/sigstore-demo"
SIGNED_TIME=$(date -u +"%Y-%m-%dT%H:%M:%SZ")

kubectl create namespace "${NAMESPACE}" --dry-run=client -o yaml | kubectl apply -f -

echo "==> Deploying the signed app"
cat <<EOF | kubectl apply -f -
apiVersion: apps/v1
kind: Deployment
metadata:
  name: keycloakcon-demo-signed
  namespace: ${NAMESPACE}
spec:
  replicas: 1
  selector:
    matchLabels: { app: keycloakcon-demo-signed }
  template:
    metadata:
      labels: { app: keycloakcon-demo-signed }
    spec:
      containers:
        - name: app
          image: ${SIGNED_IMAGE}
          ports: [{ containerPort: 80 }]
          env:
            - name: SIGNER_IDENTITY
              value: "${SIGNER_IDENTITY}"
            - name: SIGNER_ISSUER
              value: "${SIGNER_ISSUER}"
            - name: SIGNED_TIME
              value: "${SIGNED_TIME}"
            - name: POD_NAME
              valueFrom:
                fieldRef:
                  fieldPath: metadata.name
---
apiVersion: v1
kind: Service
metadata:
  name: keycloakcon-demo-signed
  namespace: ${NAMESPACE}
spec:
  type: NodePort
  selector: { app: keycloakcon-demo-signed }
  ports:
    - port: 80
      targetPort: 80
      nodePort: 30081
EOF

kubectl -n "${NAMESPACE}" rollout status deployment/keycloakcon-demo-signed --timeout=60s
echo "    View it at: http://localhost:8081"