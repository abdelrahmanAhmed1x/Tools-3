#!/usr/bin/env bash
# Simple deploy: no checks. Builds the commit pushed to GitHub (default: HEAD).
# Usage: bash openshift/deploy_2.sh [commit-sha]
set -euo pipefail
cd "$(dirname "$0")"
commit=${1:-$(git rev-parse HEAD)}

# 1. Secrets (created once, kept on later runs)
if ! oc get secret tools-secrets >/dev/null 2>&1; then
  oc create secret generic tools-secrets \
    --from-literal=tools_mysql_root_password="$(openssl rand -hex 32)" \
    --from-literal=tools_mysql_password="$(openssl rand -hex 32)" \
    --from-literal=tools_jwt_secret="$(openssl rand -hex 32)" \
    --from-literal=tools_demo_password="Assignment123!"
fi
# Admin and courier accounts use the same password as the customers: Assignment123!
oc patch secret tools-secrets -p '{"stringData":{"tools_demo_password":"Assignment123!"}}'

# 2. Config, database and build definitions
oc apply -f configmap.yaml -f mysql.yaml -f builds.yaml -f s2i.yaml
oc rollout status deployment/mysql --timeout=7m

# 3. S2I builds from GitHub
oc start-build backend --commit="$commit" --wait --follow
oc start-build frontend-s2i --commit="$commit" --wait --follow
backend=$(oc get istag backend:latest -o jsonpath='{.image.dockerImageReference}')
frontend=$(oc get istag frontend:latest -o jsonpath='{.image.dockerImageReference}')

# 4. Route and allowed origin
oc apply -f route.yaml
host=$(oc get route frontend -o jsonpath='{.spec.host}')
oc set data configmap/tools-config FRONTEND_ORIGINS="https://$host"

# 5. Deploy the built images
sed "s|image: backend:latest|image: $backend|" backend.yaml | oc apply -f -
oc rollout status deployment/backend --timeout=5m
# Put admin and courier accounts back on Assignment123! (the seeded hash), even if an older deploy changed them.
oc exec -i deployment/mysql -- bash -c 'MYSQL_PWD="$MYSQL_PASSWORD" mysql -u "$MYSQL_USER" "$MYSQL_DATABASE"' <<'SQL'
UPDATE users SET password_hash = '$2a$10$.aBiPlTUoEpRN/jqzKAwAuPlta45t7gP4Oj37ssHC4mXbtPA3ByKO'
WHERE email IN ('admin1@tracking.test', 'admin2@tracking.test',
                'courier1@tracking.test', 'courier2@tracking.test', 'courier3@tracking.test');
SQL
sed "s|image: frontend:latest|image: $frontend|" frontend.yaml | oc apply -f -
oc rollout status deployment/frontend --timeout=5m

# 6. Health checks
curl -fsS --retry 8 --retry-all-errors --retry-delay 3 "https://$host/healthz"; echo
curl -fsS --retry 8 --retry-all-errors --retry-delay 3 "https://$host/health"; echo
echo "Application URL: https://$host"
