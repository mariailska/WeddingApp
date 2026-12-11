#!/usr/bin/env bash
set -Eeuo pipefail

ROOT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
ENV_FILE="${DEPLOYMENT_ENV_FILE:-$ROOT_DIR/deployment.env}"
MANIFEST="$ROOT_DIR/k8s/weddingapp.yaml"

if [[ ! -f "$ENV_FILE" ]]; then
    printf 'Configuration file not found: %s\n' "$ENV_FILE" >&2
    printf 'Copy deployment.env.example to deployment.env and edit it first.\n' >&2
    exit 1
fi

# deployment.env uses shell assignment syntax so quoted values and special
# characters are handled consistently. Only source a trusted, owner-controlled file.
set -a
# shellcheck disable=SC1090
source "$ENV_FILE"
set +a

require_vars() {
    local name
    local missing=0
    for name in "$@"; do
        if [[ -z "${!name:-}" ]]; then
            printf 'Required setting is empty or missing: %s\n' "$name" >&2
            missing=1
        fi
    done
    (( missing == 0 )) || exit 1
}

require_vars \
    NAMESPACE IMAGE_REGISTRY IMAGE_TAG REGISTRY_USERNAME REGISTRY_PASSWORD \
    CLIENT_LOAD_BALANCER_IP \
    DB_HOST DB_PORT DB_NAME DB_USERNAME DB_PASSWORD \
    JWT_SECRET_KEY JWT_ISSUER JWT_AUDIENCE JWT_EXPIRY_MINUTES \
    ADMIN_USERNAME ADMIN_PASSWORD \
    EMAIL_SERVER EMAIL_PORT EMAIL_SENDER_NAME EMAIL_SENDER_EMAIL \
    EMAIL_USERNAME EMAIL_PASSWORD EMAIL_RECIPIENT_EMAIL EMAIL_ENABLE_SSL \
    CLOUDFLARE_TUNNEL_TOKEN

DEPLOYMENT_TIMEOUT="${DEPLOYMENT_TIMEOUT:-300s}"
if [[ ! "$NAMESPACE" =~ ^[a-z0-9]([a-z0-9-]*[a-z0-9])?$ || ${#NAMESPACE} -gt 63 ]]; then
    printf 'NAMESPACE must be a Kubernetes DNS label of at most 63 characters.\n' >&2
    exit 1
fi
if [[ "$IMAGE_REGISTRY" == *"://"* || "$IMAGE_REGISTRY" == */ || "$IMAGE_REGISTRY" =~ [[:space:]] ]]; then
    printf 'IMAGE_REGISTRY must be a registry/repository prefix without a URL scheme or trailing slash.\n' >&2
    exit 1
fi
if [[ ! "$IMAGE_TAG" =~ ^[A-Za-z0-9_][A-Za-z0-9_.-]{0,127}$ ]]; then
    printf 'IMAGE_TAG contains characters that are not valid in a container image tag.\n' >&2
    exit 1
fi
if ! python3 -c 'import ipaddress, sys; ipaddress.ip_address(sys.argv[1])' \
    "$CLIENT_LOAD_BALANCER_IP" >/dev/null 2>&1; then
    printf 'CLIENT_LOAD_BALANCER_IP must be a valid IP address.\n' >&2
    exit 1
fi
if [[ ! "$DB_PORT" =~ ^[0-9]+$ || ! "$EMAIL_PORT" =~ ^[0-9]+$ ]]; then
    printf 'DB_PORT and EMAIL_PORT must be numeric.\n' >&2
    exit 1
fi
if [[ "$EMAIL_ENABLE_SSL" != "true" && "$EMAIL_ENABLE_SSL" != "false" ]]; then
    printf 'EMAIL_ENABLE_SSL must be true or false.\n' >&2
    exit 1
fi

for command_name in docker microk8s envsubst python3; do
    if ! command -v "$command_name" >/dev/null 2>&1; then
        printf 'Required command not found: %s\n' "$command_name" >&2
        exit 1
    fi
done

if [[ ! -f "$MANIFEST" ]]; then
    printf 'Kubernetes manifest not found: %s\n' "$MANIFEST" >&2
    exit 1
fi

REGISTRY_SERVER="${IMAGE_REGISTRY%%/*}"
API_IMAGE="$IMAGE_REGISTRY/weddingapp-api:$IMAGE_TAG"
CLIENT_IMAGE="$IMAGE_REGISTRY/weddingapp-client:$IMAGE_TAG"
export REGISTRY_SERVER API_IMAGE CLIENT_IMAGE

KUBECTL=(microk8s kubectl)
TMP_DIR="$(mktemp -d)"
chmod 700 "$TMP_DIR"
trap 'rm -rf -- "$TMP_DIR"' EXIT

printf 'Checking MicroK8s readiness...\n'
microk8s status --wait-ready

printf 'Logging in to %s...\n' "$REGISTRY_SERVER"
printf '%s' "$REGISTRY_PASSWORD" |
    docker login "$REGISTRY_SERVER" --username "$REGISTRY_USERNAME" --password-stdin

printf 'Building and pushing %s and %s...\n' "$API_IMAGE" "$CLIENT_IMAGE"
docker build --pull \
    --file "$ROOT_DIR/WeddingApp.Api/Dockerfile" \
    --tag "$API_IMAGE" \
    "$ROOT_DIR"
docker build --pull \
    --file "$ROOT_DIR/WeddingApp.Client/Dockerfile" \
    --tag "$CLIENT_IMAGE" \
    "$ROOT_DIR"
docker push "$API_IMAGE"
docker push "$CLIENT_IMAGE"

printf 'Preparing Kubernetes credentials...\n'
python3 - "$TMP_DIR/runtime.env" "$TMP_DIR/cloudflare.env" "$TMP_DIR/dockerconfig.json" <<'PY'
import base64
import json
import os
import sys

runtime_path, cloudflare_path, docker_config_path = sys.argv[1:]
runtime_values = {
    "ASPNETCORE_ENVIRONMENT": "Production",
    "ASPNETCORE_URLS": "http://+:8080",
    "ConnectionStrings__DefaultConnection": (
        f"Host={os.environ['DB_HOST']};"
        f"Port={os.environ['DB_PORT']};"
        f"Database={os.environ['DB_NAME']};"
        f"Username={os.environ['DB_USERNAME']};"
        # Quote the password so semicolons in it remain part of the value.
        f'Password="{os.environ["DB_PASSWORD"].replace(chr(34), chr(34) * 2)}"'
    ),
    "JwtSettings__SecretKey": os.environ["JWT_SECRET_KEY"],
    "JwtSettings__Issuer": os.environ["JWT_ISSUER"],
    "JwtSettings__Audience": os.environ["JWT_AUDIENCE"],
    "JwtSettings__ExpiryMinutes": os.environ["JWT_EXPIRY_MINUTES"],
    "AdminAuth__Username": os.environ["ADMIN_USERNAME"],
    "AdminAuth__Password": os.environ["ADMIN_PASSWORD"],
    "EmailSettings__Server": os.environ["EMAIL_SERVER"],
    "EmailSettings__Port": os.environ["EMAIL_PORT"],
    "EmailSettings__SenderName": os.environ["EMAIL_SENDER_NAME"],
    "EmailSettings__SenderEmail": os.environ["EMAIL_SENDER_EMAIL"],
    "EmailSettings__Username": os.environ["EMAIL_USERNAME"],
    "EmailSettings__Password": os.environ["EMAIL_PASSWORD"],
    "EmailSettings__RecipientEmail": os.environ["EMAIL_RECIPIENT_EMAIL"],
    "EmailSettings__EnableSSL": os.environ["EMAIL_ENABLE_SSL"],
}

def write_env_file(path, values):
    with open(path, "w", encoding="utf-8") as output:
        for key, value in values.items():
            if "\n" in value or "\r" in value:
                raise SystemExit(f"{key} must not contain a newline")
            output.write(f"{key}={value}\n")
    os.chmod(path, 0o600)

write_env_file(runtime_path, runtime_values)
write_env_file(
    cloudflare_path,
    {"TUNNEL_TOKEN": os.environ["CLOUDFLARE_TUNNEL_TOKEN"]},
)

auth = base64.b64encode(
    f"{os.environ['REGISTRY_USERNAME']}:{os.environ['REGISTRY_PASSWORD']}".encode()
).decode()
with open(docker_config_path, "w", encoding="utf-8") as output:
    json.dump({"auths": {os.environ["REGISTRY_SERVER"]: {"auth": auth}}}, output)
os.chmod(docker_config_path, 0o600)
PY

printf 'Creating/updating namespace and secrets...\n'
"${KUBECTL[@]}" create namespace "$NAMESPACE" \
    --dry-run=client -o yaml |
    "${KUBECTL[@]}" apply -f -

"${KUBECTL[@]}" create secret generic weddingapp-runtime \
    --namespace "$NAMESPACE" \
    --from-env-file="$TMP_DIR/runtime.env" \
    --dry-run=client -o yaml |
    "${KUBECTL[@]}" apply -f -

"${KUBECTL[@]}" create secret generic weddingapp-cloudflare \
    --namespace "$NAMESPACE" \
    --from-env-file="$TMP_DIR/cloudflare.env" \
    --dry-run=client -o yaml |
    "${KUBECTL[@]}" apply -f -

"${KUBECTL[@]}" create secret generic weddingapp-registry \
    --namespace "$NAMESPACE" \
    --type=kubernetes.io/dockerconfigjson \
    --from-file=.dockerconfigjson="$TMP_DIR/dockerconfig.json" \
    --dry-run=client -o yaml |
    "${KUBECTL[@]}" apply -f -

printf 'Applying Kubernetes workloads in namespace %s...\n' "$NAMESPACE"
envsubst '${API_IMAGE} ${CLIENT_IMAGE} ${CLIENT_LOAD_BALANCER_IP}' < "$MANIFEST" |
    "${KUBECTL[@]}" apply --namespace "$NAMESPACE" -f -

printf 'Waiting for Deployments (timeout: %s)...\n' "$DEPLOYMENT_TIMEOUT"
for deployment in api client cloudflared; do
    "${KUBECTL[@]}" rollout status \
        "deployment/$deployment" \
        --namespace "$NAMESPACE" \
        --timeout="$DEPLOYMENT_TIMEOUT"
done

printf '\nDeployment complete. Current resources:\n'
"${KUBECTL[@]}" get deployments,services,pods --namespace "$NAMESPACE"
