{ kubenix, homelab, ... }:

let
  name = "tuwunel";
  dataPvcName = "${name}-data-v2";
  namespace = homelab.kubernetes.namespaces.applications;
in
{
  kubernetes.resources = {

    persistentVolumeClaims.${dataPvcName} = {
      metadata = {
        name = dataPvcName;
        inherit namespace;
      };
      spec = {
        accessModes = [ "ReadWriteOnce" ];
        storageClassName = kubenix.lib.defaultStorageClass;
        resources.requests.storage = "30Gi";
      };
    };

    deployments.${name} = {
      metadata = {
        inherit name namespace;
      };
      spec = {
        # Moved to the Oracle cluster on 2026-12-19 (.agents/features/0006-oci-cluster).
        # Kept at 0 with its data volume as the rollback copy.
        replicas = 0;
        strategy.type = "Recreate";
        selector.matchLabels.app = name;
        template = {
          metadata.labels.app = name;
          spec = {
            terminationGracePeriodSeconds = 120;
            containers = [
              {
                inherit name;
                image = "ghcr.io/matrix-construct/tuwunel:v1.9.4@sha256:0e86c6164d6c9f5b60291938eb61ad8395021c37fe58d47a963ea7edddbedaec";
                imagePullPolicy = "IfNotPresent";
                ports = [
                  {
                    name = "http";
                    containerPort = 8008;
                    protocol = "TCP";
                  }
                ];
                env = [
                  {
                    name = "TUWUNEL_CONFIG";
                    value = "/etc/tuwunel/tuwunel.toml";
                  }
                  {
                    name = "TUWUNEL_SERVER_NAME";
                    value = "josevictor.me";
                  }
                  {
                    name = "TUWUNEL_DATABASE_PATH";
                    value = "/var/lib/tuwunel";
                  }
                  {
                    name = "TZ";
                    value = homelab.timeZone;
                  }
                  {
                    name = "TUWUNEL_ADDRESS";
                    value = "0.0.0.0";
                  }
                  {
                    name = "TUWUNEL_PORT";
                    value = "8008";
                  }
                  {
                    name = "TUWUNEL_ALLOW_FEDERATION";
                    value = "false";
                  }
                  {
                    name = "TUWUNEL_ALLOW_REGISTRATION";
                    value = "true";
                  }
                  {
                    name = "TUWUNEL_REGISTRATION_TOKEN";
                    valueFrom.secretKeyRef = {
                      name = "${name}-env";
                      key = "registration_token";
                    };
                  }
                  {
                    name = "TUWUNEL_WELL_KNOWN__CLIENT";
                    value = "https://matrix.josevictor.me";
                  }
                  {
                    name = "TUWUNEL_WELL_KNOWN__SERVER";
                    value = "matrix.josevictor.me:443";
                  }
                  {
                    name = "TUWUNEL_EMERGENCY_PASSWORD";
                    valueFrom.secretKeyRef = {
                      name = "${name}-env";
                      key = "TUWUNEL_EMERGENCY_PASSWORD";
                    };
                  }
                  {
                    name = "TUWUNEL_DB_POOL_AFFINITY";
                    value = "false";
                  }
                  {
                    name = "TUWUNEL_DB_POOL_WORKERS";
                    value = "16";
                  }
                ];
                resources = {
                  requests = {
                    cpu = "100m";
                    memory = "512Mi";
                  };
                  limits = {
                    cpu = "2";
                    memory = "4Gi"; # v1.9.4 steady state ~2Gi RSS (RocksDB block cache)
                  };
                };
                securityContext = {
                  allowPrivilegeEscalation = false;
                  capabilities.drop = [ "ALL" ];
                };
                startupProbe = {
                  httpGet = {
                    path = "/_matrix/client/versions";
                    port = 8008;
                  };
                  initialDelaySeconds = 10;
                  periodSeconds = 30;
                  failureThreshold = 30;
                  timeoutSeconds = 30;
                };
                livenessProbe = {
                  httpGet = {
                    path = "/_matrix/client/versions";
                    port = 8008;
                  };
                  initialDelaySeconds = 600;
                  periodSeconds = 30;
                  failureThreshold = 5;
                  timeoutSeconds = 30;
                };
                readinessProbe = {
                  httpGet = {
                    path = "/_matrix/client/versions";
                    port = 8008;
                  };
                  initialDelaySeconds = 10;
                  periodSeconds = 30;
                  failureThreshold = 10;
                  timeoutSeconds = 30;
                };
                volumeMounts = [
                  {
                    name = "data";
                    mountPath = "/var/lib/tuwunel";
                  }
                  {
                    name = "config";
                    mountPath = "/etc/tuwunel/tuwunel.toml";
                    subPath = "tuwunel.toml";
                    readOnly = true;
                  }
                ];
              }
            ];
            volumes = [
              {
                name = "data";
                persistentVolumeClaim.claimName = dataPvcName;
              }
              {
                name = "config";
                secret.secretName = "${name}-config";
              }
            ];
          };
        };
      };
    };

    # tuwunel runs on the Oracle cluster since 2026-12-19. In-cluster callers
    # (hermes, sftpgo relay, homelab-bridge) keep using this Service; it has no
    # selector and its EndpointSlice points at the Oracle node.
    services.${name} = {
      metadata = {
        inherit name namespace;
        annotations = kubenix.lib.serviceAnnotationFor name;
      };
      spec = {
        type = "LoadBalancer";
        ports = [
          {
            name = "http";
            port = 8008;
            targetPort = 8008;
          }
        ];
      };
    };

    endpointSlices.${name} = {
      metadata = {
        inherit name namespace;
        labels = {
          "kubernetes.io/service-name" = name;
          "endpointslice.kubernetes.io/managed-by" = "homelab";
        };
      };
      addressType = "IPv4";
      ports = [
        {
          name = "http";
          port = 8008;
          protocol = "TCP";
        }
      ];
      endpoints = [
        { addresses = [ homelab.kubernetesOci.loadBalancer.address ]; }
      ];
    };

    ingresses.${name} = {
      metadata = {
        inherit name namespace;
      };
      spec = {
        ingressClassName = kubenix.lib.defaultIngressClass;
        rules = [
          {
            host = "matrix.josevictor.me";
            http = {
              paths = [
                {
                  path = "/";
                  pathType = "Prefix";
                  backend = {
                    service = {
                      inherit name;
                      port.number = 8008;
                    };
                  };
                }
              ];
            };
          }
          {
            host = "josevictor.me";
            http = {
              paths = [
                {
                  path = "/.well-known/matrix";
                  pathType = "Prefix";
                  backend = {
                    service = {
                      inherit name;
                      port.number = 8008;
                    };
                  };
                }
              ];
            };
          }
        ];
        tls = [
          {
            hosts = [
              "matrix.josevictor.me"
              "josevictor.me"
            ];
            secretName = kubenix.lib.defaultTLSSecret;
          }
        ];
      };
    };
  };
}
