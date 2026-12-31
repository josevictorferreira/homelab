{ homelab, ... }:

# Small single-instance Postgres for the Matrix bridges on the Oracle cluster
# (~410 MB of data) and Hindsight (~1.8 GB). The Service is named postgresql-rw so
# kubenix.lib.postgresHost and the bridges' DSNs work unchanged.
# Same superuser password as home, so DSNs kept in SOPS stay valid.
let
  namespace = homelab.kubernetes.namespaces.databases;
  name = "postgresql";
  labels = { "app.kubernetes.io/name" = name; };
in
{
  kubernetes.resources = {
    statefulSets.${name} = {
      metadata = { inherit name namespace labels; };
      spec = {
        serviceName = "${name}-rw";
        replicas = 1;
        selector.matchLabels = labels;
        template = {
          metadata = { inherit labels; };
          spec = {
            securityContext = {
              runAsUser = 999;
              runAsGroup = 999;
              fsGroup = 999;
            };
            containers = [
              {
                inherit name;
                # Postgres 18 on the same Debian as before, plus pgvector for Hindsight.
                image = "pgvector/pgvector:0.8.6-pg18-bookworm@sha256:2ba9ca5f2e7daa0f0e7723cba1ee9167bab54efd3640516a44ac1a928dd67e7a";
                env = [
                  {
                    name = "POSTGRES_USER";
                    valueFrom.secretKeyRef = { name = "postgresql-superuser"; key = "username"; };
                  }
                  {
                    name = "POSTGRES_PASSWORD";
                    valueFrom.secretKeyRef = { name = "postgresql-superuser"; key = "password"; };
                  }
                ];
                # Parallel index builds overflow the container's 64 MB /dev/shm, and
                # Hindsight then goes without its vector indexes.
                args = [
                  "-c" "max_connections=100"
                  "-c" "shared_buffers=256MB"
                  "-c" "max_parallel_maintenance_workers=0"
                ];
                ports = [{ name = "postgres"; containerPort = 5432; }];
                volumeMounts = [{ name = "data"; mountPath = "/var/lib/postgresql"; }];
                readinessProbe = {
                  exec.command = [ "pg_isready" "-U" "postgres" ];
                  periodSeconds = 10;
                };
                resources = {
                  requests = { cpu = "100m"; memory = "512Mi"; };
                  limits = { memory = "2Gi"; };
                };
              }
            ];
          };
        };
        volumeClaimTemplates = [
          {
            metadata.name = "data";
            spec = {
              accessModes = [ "ReadWriteOnce" ];
              storageClassName = homelab.kubernetes.storageClass;
              resources.requests.storage = "10Gi";
            };
          }
        ];
      };
    };

    services."${name}-rw" = {
      metadata = { name = "${name}-rw"; inherit namespace labels; };
      spec = {
        selector = labels;
        ports = [{ name = "postgres"; port = 5432; targetPort = 5432; }];
      };
    };
  };
}
