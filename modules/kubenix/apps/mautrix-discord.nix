{ kubenix, homelab, ... }:

let
  app = "mautrix-discord";
  dataPvcName = "${app}-v2";
  namespace = homelab.kubernetes.namespaces.applications;
in
{
  kubernetes = {
    resources = {
      persistentVolumeClaims.${dataPvcName} = {
        metadata = { inherit namespace; };
        spec = {
          accessModes = [ "ReadWriteOnce" ];
          storageClassName = kubenix.lib.defaultStorageClass;
          resources.requests.storage = "1Gi";
        };
      };

      services.${app} = {
        metadata = { inherit namespace; };
        spec = {
          selector = { inherit app; };
          ports = [
            {
              name = "http";
              port = 29334;
              targetPort = 29334;
            }
          ];
        };
      };

      deployments.${app} = {
        metadata = { inherit namespace; };
        spec = {
          # Moved to the Oracle cluster on 2026-12-19 (.agents/features/0006-oci-cluster).
          # Kept at 0 with its data volume as the rollback copy.
          replicas = 0;
          # RWO data volume: stop the old pod before starting the new one, or the
          # new pod deadlocks on Multi-Attach. Same effect as Recreate, but
          # Recreate can't be applied over the live defaulted rollingUpdate.
          strategy.rollingUpdate = {
            maxSurge = 0;
            maxUnavailable = 1;
          };
          selector.matchLabels = { inherit app; };
          template = {
            metadata.labels = { inherit app; };
            spec = {
              imagePullSecrets = [
                { name = "mau-registry-secret"; }
              ];
              initContainers = [
                {
                  name = "copy-config";
                  image = "busybox:1.37";
                  command = [
                    "sh"
                    "-c"
                    ''
                      cp /config-src/config.yaml /data/config.yaml
                      cp /registration-src/registration.yaml /data/registration.yaml
                      chmod 644 /data/config.yaml /data/registration.yaml
                    ''
                  ];
                  volumeMounts = [
                    {
                      name = "data";
                      mountPath = "/data";
                    }
                    {
                      name = "config";
                      mountPath = "/config-src";
                      readOnly = true;
                    }
                    {
                      name = "registration";
                      mountPath = "/registration-src";
                      readOnly = true;
                    }
                  ];
                }
              ];
              containers = [
                {
                  name = app;
                  image = "dock.mau.dev/mautrix/discord:v0.7.7@sha256:065405ca2f961b2687ca577c4eb65592c139d641342a9611d98b5394f30cf84a";
                  ports = [
                    {
                      name = "http";
                      containerPort = 29334;
                    }
                  ];
                  volumeMounts = [
                    {
                      name = "data";
                      mountPath = "/data";
                    }
                  ];
                  resources = {
                    requests = {
                      cpu = "100m";
                      memory = "256Mi";
                    };
                    limits = {
                      cpu = "500m";
                      memory = "512Mi";
                    };
                  };
                }
              ];
              volumes = [
                {
                  name = "data";
                  persistentVolumeClaim.claimName = dataPvcName;
                }
                {
                  name = "config";
                  secret.secretName = "mautrix-discord-config";
                }
                {
                  name = "registration";
                  secret.secretName = "mautrix-discord-registration";
                }
              ];
            };
          };
        };
      };
    };
  };
}
