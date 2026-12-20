{ kubenix, homelab, ... }:

let
  app = "sable";
  namespace = homelab.kubernetes.namespaces.applications;
  image = {
    # Upstream sable-next nightly (26.12.3-nightly.4.1132.gc34a0c). Index digest
    # (amd64 + arm64): it also runs on the Oracle node.
    repository = "git.sable.moe/sableclient/sable-next";
    tag = "c34a0c8@sha256:74e4dfe39d47eaf3b8cd2b00c78934f71db5bafdb55b77813da6de5d8b41f0a8";
    pullPolicy = "IfNotPresent";
  };
  port = 8080;

  # Static SPA served by Caddy; this file replaces the bundled /app/config.json.
  # Login goes straight to matrix.josevictor.me, which also serves its own
  # .well-known for the josevictor.me server name. GIFs are left out:
  # Sable can only send them through a Matrix media proxy, and tuwunel does not
  # fetch remote media with federation disabled.
  config = {
    branding.appName = "Sable";
    defaultHomeserver = 0;
    homeserverList = [ "matrix.${homelab.domain}" ];
    allowCustomHomeservers = true;
    disableAccountSwitcher = false;
    hideUsernamePasswordFields = false;
    featuredCommunities.servers = [ ];
    # Sort rooms inside spaces (e.g. the WhatsApp/Slack/Discord bridge spaces)
    # by last activity instead of the space's own order.
    settingsDefaults.spaceSort = "recent";
  };

  # A subPath-mounted ConfigMap is never refreshed by the kubelet (see
  # apps/AGENTS.md); hashing the config into a pod annotation rolls the pod.
  configHash = builtins.hashString "sha256" (builtins.toJSON config);

  # Sable runs on the Oracle cluster since 2026-12-19. At home only the route
  # stays: a selectorless Service whose EndpointSlice points at the Oracle
  # node, so LAN clients sent to the home ingress still reach it.
  onOracle = homelab ? kubernetesHome;
in
if !onOracle then {
  kubernetes.resources = {
    services.${app} = {
      metadata = {
        name = app;
        inherit namespace;
        annotations = kubenix.lib.serviceAnnotationFor app;
      };
      spec = {
        type = "LoadBalancer";
        ports = [
          {
            name = "http";
            inherit port;
            targetPort = port;
          }
        ];
      };
    };

    endpointSlices.${app} = {
      metadata = {
        name = app;
        inherit namespace;
        labels = {
          "kubernetes.io/service-name" = app;
          "endpointslice.kubernetes.io/managed-by" = "homelab";
        };
      };
      addressType = "IPv4";
      ports = [
        {
          name = "http";
          inherit port;
          protocol = "TCP";
        }
      ];
      endpoints = [
        { addresses = [ homelab.kubernetesOci.loadBalancer.address ]; }
      ];
    };

    ingresses.${app} = {
      metadata = {
        name = app;
        inherit namespace;
      };
      spec = {
        ingressClassName = kubenix.lib.defaultIngressClass;
        rules = [
          {
            host = kubenix.lib.domainFor app;
            http.paths = [
              {
                path = "/";
                pathType = "Prefix";
                backend.service = {
                  name = app;
                  port.number = port;
                };
              }
            ];
          }
        ];
        tls = [
          {
            hosts = [ (kubenix.lib.domainFor app) ];
            secretName = kubenix.lib.defaultTLSSecret;
          }
        ];
      };
    };
  };
} else {
  submodules.instances.${app} = {
    submodule = "release";
    args = {
      inherit namespace image port;
      resources = {
        requests = {
          cpu = "50m";
          memory = "64Mi";
        };
        limits = {
          cpu = "200m";
          memory = "128Mi";
        };
      };
      config = {
        filename = "config.json";
        mountPath = "/app";
        data = config;
      };
      values = {
        controllers.main.pod.annotations."${app}.${homelab.domain}/config-hash" = configHash;
        controllers.main.containers.main = {
          # Caddy listens on :8080 as nobody and needs no capabilities.
          securityContext = {
            allowPrivilegeEscalation = false;
            capabilities.drop = [ "ALL" ];
          };
          probes = {
            liveness = {
              enabled = true;
              custom = true;
              spec = {
                httpGet = {
                  path = "/";
                  inherit port;
                };
                periodSeconds = 30;
                timeoutSeconds = 5;
                failureThreshold = 3;
              };
            };
            readiness = {
              enabled = true;
              custom = true;
              spec = {
                httpGet = {
                  path = "/";
                  inherit port;
                };
                periodSeconds = 10;
                timeoutSeconds = 5;
                failureThreshold = 3;
              };
            };
          };
        };
      };
    };
  };
}
