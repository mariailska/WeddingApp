# MicroK8s deployment

The deployment uses the existing API and client Dockerfiles. PostgreSQL is
external: provide a database host reachable from the cluster in
`deployment.env`; no database workload or persistent volume is installed.

## Prerequisites

- Docker on the build machine.
- `kubectl` configured with a context that reaches the remote MicroK8s
  cluster.
- Python 3 and `envsubst` (provided by `gettext-base`) on the build machine.
- A registry the cluster nodes can reach. For an HTTP registry such as
  `registry.cuba.local`, Docker on the build machine must trust it.

The script builds on the build machine and deploys to the remote cluster. It
does not require MicroK8s to be installed locally.

## Deploy

1. Copy `deployment.env.example` to `deployment.env`.
2. Set the registry, image tag, database connection details, application
   secrets, email settings, and Cloudflare Tunnel token.
3. Keep the file private:

   ```bash
   chmod 600 deployment.env
   ```

4. Set `KUBE_CONTEXT` if the active context is not the intended remote cluster.
5. Run:

   ```bash
   bash scripts/deploy-microk8s.sh
   ```

`deployment.env` is the default input. To use another file:

```bash
DEPLOYMENT_ENV_FILE=/path/to/other.env bash scripts/deploy-microk8s.sh
```

The script builds and pushes `weddingapp-api` and `weddingapp-client` under
`IMAGE_REGISTRY` with `IMAGE_TAG`, creates/updates application Secrets, applies
the workloads, and waits for their rollouts. Registry authentication is not
configured by the script; anonymous pulls must be allowed from the cluster.

## Insecure HTTP registry

If the registry uses plain HTTP or a self-signed certificate, Docker must be
configured to trust it. On the build machine, add the registry to
`/etc/docker/daemon.json` and restart Docker:

```bash
sudo mkdir -p /etc/docker
sudo tee /etc/docker/daemon.json >/dev/null <<'JSON'
{
  "insecure-registries": ["registry.cuba.local"]
}
JSON
sudo systemctl restart docker
```

If `/etc/docker/daemon.json` already exists, merge the `insecure-registries`
key instead of overwriting the file. Then verify:

```bash
docker info | grep -A5 'Insecure Registries'
docker pull registry.cuba.local/discordbroker:latest
```

Set `REGISTRY_INSECURE=true` in `deployment.env` so the deployment script
checks this configuration before building.

## Image delivery and architecture

The remote cluster must resolve the registry hostname and pull from it. A
registry on `localhost` is not reachable from remote nodes.

`TARGET_PLATFORM` defaults to `linux/amd64`. Set it to `linux/arm64` if the
cluster is arm64. Use a unique `IMAGE_TAG` for each deployment rather than
`latest`.

## Networking

The client Service is named `client`, and the API Service is named `api` to
match the existing Nginx `/api/` proxy. The client Service is `LoadBalancer`
and sets both MetalLB annotations for compatibility: `metallb.io/loadBalancerIPs`
(MetalLB 0.14.9 and newer) and `metallb.universe.tf/loadBalancerIPs` (0.13.x).
`CLIENT_LOAD_BALANCER_IP` must belong to a MetalLB pool on the remote cluster
and must not already be allocated. The API remains internal as `ClusterIP`.

Configure the Cloudflare Tunnel's public hostname in the Cloudflare dashboard
to forward to `http://client:80` in the same Kubernetes namespace. This setup
does not create an Ingress or configure Cloudflare DNS/hostname routing.

## Database migrations

The API applies EF Core migrations when it starts. The API Deployment uses
`strategy: Recreate` so two API pods do not run migrations concurrently. This
causes brief downtime during an API update. Ensure the configured database is
reachable and the schema account can apply migrations before deploying.

The API's startup probe allows time for migrations to complete.
