# MicroK8s deployment

The deployment uses the existing API and client Dockerfiles. PostgreSQL is
external: provide a database host reachable from the cluster in
`deployment.env`; no database workload or persistent volume is installed.

## Deploy

1. Copy `deployment.env.example` to `deployment.env`.
2. Set the registry, registry credentials, database connection details,
   application secrets, email settings, and Cloudflare Tunnel token.
3. Keep the file private (`chmod 600 deployment.env`).
4. Install Docker, MicroK8s, Python 3, and `envsubst` (provided by
   `gettext-base`) on the deployment machine. The machine needs permission to
   run Docker and `microk8s kubectl`.
5. Run `bash scripts/deploy-microk8s.sh` from any directory.

The script builds and pushes `weddingapp-api` and `weddingapp-client` under
`IMAGE_REGISTRY` with `IMAGE_TAG`, creates/updates application Secrets, applies
the workloads, and waits for their rollouts. Registry authentication is not
configured by the script: for a private registry, log Docker in before
deploying and configure image-pull credentials on the namespace's default
ServiceAccount (or use a cluster-level credential provider). Anonymous pulls
must be allowed from the cluster when no pull credentials are configured.

The client Service is named `client`, and the API Service is named `api` to
match the existing Nginx `/api/` proxy. The client Service is `LoadBalancer`
and uses `CLIENT_LOAD_BALANCER_IP` from `deployment.env` as its
`loadBalancerIP`. Set it to an unused address from the cluster's MetalLB pool;
the API remains internal as `ClusterIP`. Configure the Cloudflare Tunnel's
public hostname in the Cloudflare dashboard to forward to `http://client:80`
in the same Kubernetes namespace. This setup does not create an Ingress or
configure Cloudflare DNS/hostname routing.

The API applies EF Core migrations when it starts. Ensure the configured
database is reachable and the schema account can apply migrations before
deploying. The API's startup probe allows time for that migration to complete.
