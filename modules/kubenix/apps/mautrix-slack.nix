{ kubenix, homelab, ... }:

let
  app = "mautrix-slack";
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
              port = 29333;
              targetPort = 29333;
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
                  resources = {
                    limits = {
                      cpu = "50m";
                      memory = "64Mi";
                    };
                    requests = {
                      cpu = "50m";
                      memory = "64Mi";
                    };
                  };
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
                  image = "dock.mau.dev/mautrix/slack:v0.2610.0@sha256:0de822d47926b7077322a4fa9f349cd024af13107ab4bc63a0962dc53ef72a63";
                  ports = [
                    {
                      name = "http";
                      containerPort = 29333;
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
                  secret.secretName = "mautrix-slack-config";
                }
                {
                  name = "registration";
                  secret.secretName = "mautrix-slack-registration";
                }
              ];
            };
          };
        };
      };
    };
  };
}
