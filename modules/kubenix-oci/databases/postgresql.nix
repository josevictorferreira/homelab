{ homelab, ... }:

# Small single-instance Postgres for the Matrix bridges on the Oracle cluster
# (~410 MB of data). The Service is named postgresql-rw so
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
                image = "postgres:18-bookworm@sha256:d010eedf02d9fddccef1645e12d6ea4154b2b412606e130bc2149740613fcbc0";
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
                args = [ "-c" "max_connections=100" "-c" "shared_buffers=256MB" ];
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
