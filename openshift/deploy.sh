#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"

if (( $# > 1 )) || [[ ${1:-} && ! ${1:-} =~ ^[0-9a-f]{40}$ ]]; then
  echo "Usage: deploy.sh [full Git commit SHA]. With no argument, build the local source." >&2
  exit 2
fi
for tool in oc openssl curl git; do
  command -v "$tool" >/dev/null || { echo "Install $tool first." >&2; exit 1; }
done
oc whoami >/dev/null
context=$(oc config current-context)
namespace=$(oc --context "$context" project -q)
[[ -n "$namespace" ]] || { echo "Select your OpenShift project first." >&2; exit 1; }
cluster=(oc --context "$context" -n "$namespace")
echo "Deploying Tools-3 in project $namespace (context $context)."

build_request=instantiate
if [[ -z ${1:-} ]]; then build_request=instantiatebinary; fi
for resource in deployments services configmaps secrets persistentvolumeclaims routes imagestreams buildconfigs; do
  "${cluster[@]}" auth can-i create "$resource" --quiet ||
    { echo "Cannot create $resource in $namespace." >&2; exit 1; }
done
"${cluster[@]}" auth can-i create buildconfigs --subresource="$build_request" --quiet ||
  { echo "BuildConfig $build_request is unavailable in $namespace." >&2; exit 1; }

bash secrets.sh --context "$context" -n "$namespace"
"${cluster[@]}" apply -f configmap.yaml -f mysql.yaml -f builds.yaml -f s2i.yaml
"${cluster[@]}" rollout status deployment/mysql --timeout=7m

if [[ ${1:-} ]]; then
  input="--commit=$1"
else
  work_dir=$(mktemp -d)
  trap 'rm -rf -- "$work_dir"' EXIT
  bash source-archive.sh "$work_dir/source.tar.gz"
  input="--from-archive=$work_dir/source.tar.gz"
fi

build_image() {
  local config=$1 stream=$2 build digest repository
  echo "Building $config..." >&2
  if ! build=$("${cluster[@]}" start-build "$config" "$input" --wait -o name); then
    if [[ -n "$build" ]]; then "${cluster[@]}" logs "$build" >&2; fi
    return 1
  fi
  digest=$("${cluster[@]}" get "$build" -o jsonpath='{.status.output.to.imageDigest}')
  repository=$("${cluster[@]}" get imagestream "$stream" -o jsonpath='{.status.dockerImageRepository}')
  if [[ ! "$digest" =~ ^sha256:[0-9a-f]{64}$ || ! "$repository" =~ ^[a-z0-9./:-]+$ ]]; then
    echo "Missing digest or registry repository for $build." >&2
    return 1
  fi
  printf '%s@%s\n' "$repository" "$digest"
}

backend=$(build_image backend backend)
frontend=$(build_image frontend-s2i frontend)

# OpenShift assigns the host. Add it to the existing CORS and CSRF allowlist.
"${cluster[@]}" apply -f route.yaml
host=$("${cluster[@]}" get route frontend -o jsonpath='{.spec.host}')
test -n "$host"
"${cluster[@]}" set data configmap/tools-config FRONTEND_ORIGINS="https://$host"

# Apply each manifest with the exact image from its completed Build.
sed "s|image: backend:latest|image: $backend|" backend.yaml | "${cluster[@]}" apply -f -
"${cluster[@]}" rollout status deployment/backend --timeout=5m
sed "s|image: frontend:latest|image: $frontend|" frontend.yaml | "${cluster[@]}" apply -f -
"${cluster[@]}" rollout status deployment/frontend --timeout=5m

curl -fsS --retry 8 --retry-all-errors --retry-delay 3 --max-time 10 "https://$host/healthz"
curl -fsS --retry 8 --retry-all-errors --retry-delay 3 --max-time 10 "https://$host/health"
printf '\nApplication URL: https://%s\n' "$host"
