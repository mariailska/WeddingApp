#!/usr/bin/env bash
set -Eeuo pipefail

ROOT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
ENV_FILE="${DEPLOYMENT_ENV_FILE:-$ROOT_DIR/deployment.env}"
MANIFEST="$ROOT_DIR/k8s/weddingapp.yaml"

fail() {
    printf '%s\n' "$*" >&2
    exit 1
}

if [[ ! -f "$ENV_FILE" ]]; then
    fail "Configuration file not found: $ENV_FILE
Copy deployment.env.example to deployment.env and edit it first."
fi

for command_name in docker kubectl envsubst python3; do
    command -v "$command_name" >/dev/null 2>&1 ||
        fail "Required command not found: $command_name"
done

TMP_DIR="$(mktemp -d)"
chmod 700 "$TMP_DIR"
trap 'rm -rf -- "$TMP_DIR"' EXIT

# Parse dotenv-style assignments as data, then source only the safely quoted
# generated file. Never execute deployment.env itself as a shell script.
python3 - "$ENV_FILE" "$TMP_DIR/parsed.env" <<'PY'
import re
import shlex
import sys

source_path, parsed_path = sys.argv[1:]
values = {}
with open(source_path, encoding="utf-8") as source:
    for line_number, raw_line in enumerate(source, start=1):
        line = raw_line.rstrip("\r\n").strip()
        if not line or line.startswith("#"):
            continue
        if "=" not in line:
            raise SystemExit(
                f"{source_path}:{line_number}: expected KEY=VALUE (not a shell command)"
            )
        key, raw_value = line.split("=", 1)
        key = key.strip()
        raw_value = raw_value.strip()
        if not re.fullmatch(r"[A-Za-z_][A-Za-z0-9_]*", key):
            raise SystemExit(f"{source_path}:{line_number}: invalid setting name")
        if key in values:
            raise SystemExit(f"{source_path}:{line_number}: duplicate setting {key}")

        if raw_value[:1] in ("'", '"'):
            try:
                tokens = shlex.split(raw_value, posix=True)
            except ValueError as error:
                raise SystemExit(
                    f"{source_path}:{line_number}: invalid quoting: {error}"
                )
            if len(tokens) != 1:
                raise SystemExit(
                    f"{source_path}:{line_number}: quoted value must be a single token"
                )
            value = tokens[0]
        else:
            # Unquoted values are literal: preserve spaces, backslashes and #.
            value = raw_value

        if "\n" in value or "\r" in value:
            raise SystemExit(
                f"{source_path}:{line_number}: value must not contain a newline"
            )
        values[key] = value

with open(parsed_path, "w", encoding="utf-8") as output:
    for key, value in values.items():
        output.write(f"{key}={shlex.quote(value)}\n")
PY

set -a
# shellcheck disable=SC1090
source "$TMP_DIR/parsed.env"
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
    NAMESPACE IMAGE_REGISTRY IMAGE_TAG CLIENT_LOAD_BALANCER_IP \
    DB_HOST DB_PORT DB_NAME DB_USERNAME DB_PASSWORD \
    JWT_SECRET_KEY JWT_ISSUER JWT_AUDIENCE JWT_EXPIRY_MINUTES \
    ADMIN_USERNAME ADMIN_PASSWORD \
    EMAIL_SERVER EMAIL_PORT EMAIL_SENDER_NAME EMAIL_SENDER_EMAIL \
    EMAIL_USERNAME EMAIL_PASSWORD EMAIL_RECIPIENT_EMAIL EMAIL_ENABLE_SSL \
    CLOUDFLARE_TUNNEL_TOKEN

KUBECTL_CMD="${KUBECTL_CMD:-kubectl}"
KUBE_CONTEXT="${KUBE_CONTEXT:-}"
TARGET_PLATFORM="${TARGET_PLATFORM:-linux/amd64}"
CLOUDFLARED_IMAGE="${CLOUDFLARED_IMAGE:-cloudflare/cloudflared:latest}"
DEPLOYMENT_TIMEOUT="${DEPLOYMENT_TIMEOUT:-600s}"
REGISTRY_INSECURE="${REGISTRY_INSECURE:-false}"

if [[ ! "$NAMESPACE" =~ ^[a-z0-9]([a-z0-9-]*[a-z0-9])?$ || ${#NAMESPACE} -gt 63 ]]; then
    fail "NAMESPACE must be a Kubernetes DNS label of at most 63 characters."
fi
if [[ "$IMAGE_REGISTRY" == *"://"* || "$IMAGE_REGISTRY" == */ || "$IMAGE_REGISTRY" =~ [[:space:]] ]]; then
    fail "IMAGE_REGISTRY must be a registry/repository prefix without a URL scheme or trailing slash."
fi
if [[ ! "$IMAGE_TAG" =~ ^[A-Za-z0-9_][A-Za-z0-9_.-]{0,127}$ ]]; then
    fail "IMAGE_TAG contains characters that are not valid in a container image tag."
fi
if ! python3 -c 'import ipaddress, sys; ipaddress.ip_address(sys.argv[1])' \
    "$CLIENT_LOAD_BALANCER_IP" >/dev/null 2>&1; then
    fail "CLIENT_LOAD_BALANCER_IP must be a valid IP address."
fi
if [[ ! "$DB_PORT" =~ ^[0-9]+$ || ! "$EMAIL_PORT" =~ ^[0-9]+$ ]]; then
    fail "DB_PORT and EMAIL_PORT must be numeric."
fi
if [[ "$EMAIL_ENABLE_SSL" != "true" && "$EMAIL_ENABLE_SSL" != "false" ]]; then
    fail "EMAIL_ENABLE_SSL must be true or false."
fi
if [[ "$REGISTRY_INSECURE" != "true" && "$REGISTRY_INSECURE" != "false" ]]; then
    fail "REGISTRY_INSECURE must be true or false."
fi
if [[ ! "$DEPLOYMENT_TIMEOUT" =~ ^[0-9]+(s|m|h)?$ ]]; then
    fail "DEPLOYMENT_TIMEOUT must be a kubectl duration such as 300s or 10m."
fi
if (( ${#JWT_SECRET_KEY} < 32 )); then
    printf 'Warning: JWT_SECRET_KEY is shorter than 32 characters.\n' >&2
fi
if [[ "$IMAGE_TAG" == "latest" ]]; then
    printf 'Warning: IMAGE_TAG=latest is not reproducible; prefer a unique tag.\n' >&2
fi

if [[ ! -f "$MANIFEST" ]]; then
    fail "Kubernetes manifest not found: $MANIFEST"
fi

read -r -a KUBECTL <<< "$KUBECTL_CMD"
(( ${#KUBECTL[@]} > 0 )) || fail "KUBECTL_CMD is empty."
if [[ -n "$KUBE_CONTEXT" ]]; then
    KUBECTL+=(--context "$KUBE_CONTEXT")
fi

API_IMAGE="$IMAGE_REGISTRY/weddingapp-api:$IMAGE_TAG"
CLIENT_IMAGE="$IMAGE_REGISTRY/weddingapp-client:$IMAGE_TAG"
export API_IMAGE CLIENT_IMAGE CLIENT_LOAD_BALANCER_IP CLOUDFLARED_IMAGE

docker info >/dev/null 2>&1 ||
    fail "Docker daemon is not reachable. Start Docker and try again."

if [[ "$REGISTRY_INSECURE" == "true" ]]; then
    REGISTRY_HOST="${IMAGE_REGISTRY%%/*}"
    REGISTRY_CONFIG_JSON="$(docker info --format '{{json .RegistryConfig}}')"
    if ! python3 - "$REGISTRY_HOST" "$REGISTRY_CONFIG_JSON" <<'PY'
import ipaddress
import json
import socket
import sys

host, raw_config = sys.argv[1], sys.argv[2]
config = json.loads(raw_config or "{}") or {}
candidates = {host}
try:
    candidates.add(socket.gethostbyname(host))
except OSError:
    pass

for name, details in config.get("IndexConfigs", {}).items():
    if details.get("Secure") is False and name in {host, f"{host}:80"}:
        sys.exit(0)

for entry in config.get("InsecureRegistryCIDRs", []):
    entry = entry.strip()
    if entry in candidates or entry.removesuffix(":80") in candidates:
        sys.exit(0)
    try:
        network = ipaddress.ip_network(entry, strict=False)
    except ValueError:
        continue
    for candidate in candidates:
        try:
            if ipaddress.ip_address(candidate) in network:
                sys.exit(0)
        except ValueError:
            continue
sys.exit(1)
PY
    then
        fail "Docker does not trust $REGISTRY_HOST as an insecure registry.

Add it to /etc/docker/daemon.json:
  {
    \"insecure-registries\": [\"$REGISTRY_HOST\"]
  }

Then restart Docker:
  sudo systemctl restart docker

Verify with:
  docker info | grep -A5 'Insecure Registries'
  docker pull $REGISTRY_HOST/discordbroker:latest"
    fi
fi

printf 'Using Kubernetes context: '
if [[ -n "$KUBE_CONTEXT" ]]; then
    printf '%s\n' "$KUBE_CONTEXT"
else
    "${KUBECTL[@]}" config current-context
fi

printf 'Checking remote cluster...\n'
"${KUBECTL[@]}" cluster-info
"${KUBECTL[@]}" get nodes
"${KUBECTL[@]}" wait --for=condition=Ready node --all --timeout=120s

if "${KUBECTL[@]}" get crd ipaddresspools.metallb.io >/dev/null 2>&1; then
    printf 'MetalLB address pools:\n'
    "${KUBECTL[@]}" get ipaddresspool -n metallb-system
else
    printf 'Warning: MetalLB IPAddressPool CRD not found; LoadBalancer may stay pending.\n' >&2
fi

printf 'Building %s and %s...\n' "$API_IMAGE" "$CLIENT_IMAGE"
BUILD_ARGS=(build --pull)
if [[ -n "$TARGET_PLATFORM" ]]; then
    BUILD_ARGS+=(--platform "$TARGET_PLATFORM")
fi
docker "${BUILD_ARGS[@]}" \
    --file "$ROOT_DIR/WeddingApp.Api/Dockerfile" \
    --tag "$API_IMAGE" \
    "$ROOT_DIR"
docker "${BUILD_ARGS[@]}" \
    --file "$ROOT_DIR/WeddingApp.Client/Dockerfile" \
    --tag "$CLIENT_IMAGE" \
    "$ROOT_DIR"

printf 'Pushing images...\n'
docker push "$API_IMAGE"
docker push "$CLIENT_IMAGE"

printf 'Preparing application Secrets...\n'
python3 - "$TMP_DIR/secrets.yaml" "$TMP_DIR/checksums.env" <<'PY'
import hashlib
import json
import os
import sys

secrets_path, checksums_path = sys.argv[1:]

def quote(value: str) -> str:
    return '"' + value.replace('"', '""') + '"'

runtime = {
    "ASPNETCORE_ENVIRONMENT": "Production",
    "ASPNETCORE_URLS": "http://+:8080",
    "ConnectionStrings__DefaultConnection": (
        f"Host={quote(os.environ['DB_HOST'])};"
        f"Port={quote(os.environ['DB_PORT'])};"
        f"Database={quote(os.environ['DB_NAME'])};"
        f"Username={quote(os.environ['DB_USERNAME'])};"
        f"Password={quote(os.environ['DB_PASSWORD'])}"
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
cloudflare = {"TUNNEL_TOKEN": os.environ["CLOUDFLARE_TUNNEL_TOKEN"]}

def checksum(values):
    payload = json.dumps(values, sort_keys=True, ensure_ascii=False, separators=(",", ":"))
    return hashlib.sha256(payload.encode("utf-8")).hexdigest()

def secret_yaml(name, values):
    lines = [
        "apiVersion: v1",
        "kind: Secret",
        "metadata:",
        f"  name: {name}",
        "type: Opaque",
        "stringData:",
    ]
    for key in sorted(values):
        lines.append(f"  {key}: {json.dumps(values[key], ensure_ascii=False)}")
    return "\n".join(lines) + "\n"

with open(secrets_path, "w", encoding="utf-8") as output:
    output.write(secret_yaml("weddingapp-runtime", runtime))
    output.write("---\n")
    output.write(secret_yaml("weddingapp-cloudflare", cloudflare))
os.chmod(secrets_path, 0o600)

with open(checksums_path, "w", encoding="utf-8") as output:
    output.write(f"APP_CONFIG_CHECKSUM={checksum(runtime)}\n")
    output.write(f"CLOUDFLARE_CONFIG_CHECKSUM={checksum(cloudflare)}\n")
os.chmod(checksums_path, 0o600)
PY

# shellcheck disable=SC1090
source "$TMP_DIR/checksums.env"
export APP_CONFIG_CHECKSUM CLOUDFLARE_CONFIG_CHECKSUM

printf 'Creating/updating namespace and secrets...\n'
"${KUBECTL[@]}" create namespace "$NAMESPACE" \
    --dry-run=client -o yaml |
    "${KUBECTL[@]}" apply -f -

"${KUBECTL[@]}" apply --namespace "$NAMESPACE" -f "$TMP_DIR/secrets.yaml"

printf 'Applying Kubernetes workloads in namespace %s...\n' "$NAMESPACE"
envsubst '${API_IMAGE} ${CLIENT_IMAGE} ${CLIENT_LOAD_BALANCER_IP} ${APP_CONFIG_CHECKSUM} ${CLOUDFLARE_CONFIG_CHECKSUM} ${CLOUDFLARED_IMAGE}' < "$MANIFEST" |
    "${KUBECTL[@]}" apply --namespace "$NAMESPACE" -f -

printf 'Waiting for Deployments (timeout: %s)...\n' "$DEPLOYMENT_TIMEOUT"
for deployment in api client cloudflared; do
    "${KUBECTL[@]}" rollout status \
        "deployment/$deployment" \
        --namespace "$NAMESPACE" \
        --timeout="$DEPLOYMENT_TIMEOUT"
done

printf 'Verifying client external IP...\n'
ACTUAL_LB_IP=""
for _ in $(seq 1 30); do
    ACTUAL_LB_IP="$("${KUBECTL[@]}" get service client \
        --namespace "$NAMESPACE" \
        -o jsonpath='{.status.loadBalancer.ingress[0].ip}' 2>/dev/null || true)"
    [[ -n "$ACTUAL_LB_IP" ]] && break
    sleep 2
done
if [[ "$ACTUAL_LB_IP" != "$CLIENT_LOAD_BALANCER_IP" ]]; then
    printf 'Error: client Service external IP is %s; expected %s.\n' \
        "${ACTUAL_LB_IP:-<none>}" "$CLIENT_LOAD_BALANCER_IP" >&2
    exit 1
fi
printf 'Client external IP: %s\n' "$ACTUAL_LB_IP"

printf '\nDeployment complete. Current resources:\n'
"${KUBECTL[@]}" get deployments,services,pods --namespace "$NAMESPACE"
"${KUBECTL[@]}" get service client --namespace "$NAMESPACE" -o wide
