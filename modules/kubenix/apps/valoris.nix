{ homelab, ... }:

let
  imageTag = "latest";
  namespace = homelab.kubernetes.namespaces.applications;
  bucketName = "valoris-s3";
  secretName = "valoris-config";
in
{
  submodules.instances = {
    valoris = {
      submodule = "release";
      args = {
        inherit namespace;
        image = {
          repository = "ghcr.io/josevictorferreira/valoris-frontend";
          tag = imageTag;
          pullPolicy = "Always";
        };
        port = 80;
        resources = {
          limits = {
            memory = "1Gi";
          };
          requests = {
            memory = "256Mi";
          };
        };
        priorityClassName = "preemptible";
        values = {
          defaultPodOptions = {
            imagePullSecrets = [
              { name = "ghcr-registry-secret"; }
            ];
          };
          controllers.main.containers.main = {
            envFrom = [
              { secretRef.name = secretName; }
              { secretRef.name = "valoris-s3"; }
            ];
            env = {
              KEYCLOAK_AUTHORITY.value = "https://identity.josevictor.me/realms/valoris";
              KEYCLOAK_CLIENT_ID.value = "valoris-frontend";
            };
          };
        };
      };
    };
    valoris-backend = {
      submodule = "release";
      args = {
        inherit namespace;
        image = {
          repository = "ghcr.io/josevictorferreira/valoris-backend";
          tag = imageTag;
          pullPolicy = "Always";
        };
        port = 80;
        command = [
          "bundle"
          "exec"
          "rails"
          "server"
          "-p"
          "80"
        ];
        resources = {
          limits = {
            memory = "512Mi";
          };
          requests = {
            memory = "256Mi";
          };
        };
        priorityClassName = "preemptible";
        values = {
          defaultPodOptions = {
            imagePullSecrets = [
              { name = "ghcr-registry-secret"; }
            ];
          };
          controllers.main.containers.main = {
            envFrom = [
              { secretRef.name = secretName; }
              { secretRef.name = "valoris-s3"; }
            ];
            env = {
              KEYCLOAK_ISSUER.value = "https://identity.josevictor.me/realms/valoris";
              KEYCLOAK_JWKS_URL.value = "http://keycloak.apps.svc.cluster.local:8080/realms/valoris/protocol/openid-connect/certs";
              KEYCLOAK_AZP.value = "valoris-frontend";
              OPENJEV_SERVICE_URL.value = "http://10.10.10.10:8102";
              OPENJEV_SERVICE_ENABLED.value = "true";
              CAMOFOX_URL.value = "http://camofox.apps.svc.cluster.local:9377";
            };
          };
        };
      };
    };
    valoris-worker = {
      submodule = "release";
      args = {
        inherit namespace;
        image = {
          repository = "ghcr.io/josevictorferreira/valoris-backend";
          tag = imageTag;
          pullPolicy = "Always";
        };
        port = 3000;
        command = [
          "bundle"
          "exec"
          "bin/jobs"
          "start"
        ];
        resources = {
          # Worker runs SolidQueue ForkSupervisor (supervisor + dispatcher + scheduler + worker).
          # In-flight scraping, image downloads and geometry parsing can reach ~800-900MiB.
          # Worker recycler restarts worker fork when RSS exceeds SOLID_QUEUE_WORKER_MAX_RSS_MB.
          limits = {
            memory = "1536Mi";
          };
          requests = {
            memory = "512Mi";
          };
        };
        priorityClassName = "preemptible";
        values = {
          defaultPodOptions = {
            imagePullSecrets = [
              { name = "ghcr-registry-secret"; }
            ];
          };
          # Paused 2026-12-19: Postgres's data volume is full and Ceph is at 96 %.
          # The worker's scraping jobs are the main writer. Set back to 1 once
          # there is space again.
          controllers.main.replicas = 0;
          controllers.main.containers.main = {
            envFrom = [
              { secretRef.name = secretName; }
              { secretRef.name = "valoris-s3"; }
            ];
            env = {
              # One scraping job at a time.
              JOB_THREADS.value = "1";
              # Recycle worker process when RSS exceeds 600MB
              SOLID_QUEUE_WORKER_MAX_RSS_MB.value = "600";
              OPENJEV_SERVICE_URL.value = "http://10.10.10.10:8102";
              OPENJEV_SERVICE_ENABLED.value = "true";
              # Shared Camoufox (anti-detect Firefox) engine used by the scrapers
              CAMOFOX_URL.value = "http://camofox.apps.svc.cluster.local:9377";
            };
          };
        };
      };
    };
  };

  kubernetes = {
    resources = {
      objectbucketclaim."valoris-s3" = {
        metadata = {
          inherit namespace;
        };
        spec = {
          inherit bucketName;
          storageClassName = "rook-ceph-objectstore";
        };
      };
    };
  };
}
