#!/usr/bin/env bash
set -euo pipefail

# Pass oc arguments, for example -n my-project, when running outside deploy.sh.
secret=$(oc "$@" get secret tools-secrets --ignore-not-found \
  -o go-template='{{if .metadata.name}}{{if and (index .data "tools_mysql_root_password") (index .data "tools_mysql_password") (index .data "tools_jwt_secret") (index .data "tools_demo_password")}}valid{{else}}invalid{{end}}{{end}}')
case "$secret" in
  valid) exit 0 ;;
  invalid) echo "tools-secrets is missing one or more required keys." >&2; exit 1 ;;
esac

# A retained PVC still expects its original database password.
if [[ -n $(oc "$@" get pvc mysql-data --ignore-not-found -o name) ]]; then
  echo "Restore tools-secrets from backup before reusing mysql-data." >&2
  exit 1
fi

umask 077
secret_dir=$(mktemp -d)
trap 'rm -rf -- "$secret_dir"' EXIT
for key in tools_mysql_root_password tools_mysql_password tools_jwt_secret tools_demo_password; do
  openssl rand -hex 32 | tr -d '\n' > "$secret_dir/$key"
done
oc "$@" create secret generic tools-secrets \
  --from-file="$secret_dir/tools_mysql_root_password" \
  --from-file="$secret_dir/tools_mysql_password" \
  --from-file="$secret_dir/tools_jwt_secret" \
  --from-file="$secret_dir/tools_demo_password"
