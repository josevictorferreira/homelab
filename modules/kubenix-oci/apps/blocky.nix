{ lib
, kubenix
, homelab
, ...
}:

# Second Blocky, on the Oracle node, so DNS keeps answering while the home
# machines are off. Config is shared with home (blocky-config.enc.nix).
# servicelb publishes port 53 on the node's addresses, including its Tailscale IP.
let
  namespace = homelab.kubernetes.namespaces.applications;
  app = "blocky";

  # Blocky reads its config only at start; hashing it into the pod template
  # rolls the pods whenever the config changes.
  blockyConfig = import ../../kubenix/apps/blocky-config.enc.nix { inherit lib kubenix homelab; };
  configHash = builtins.hashString "sha256"
    blockyConfig.kubernetes.resources.configMaps.blocky.data."config.yml";
in
{
  submodules.instances."${app}" = {
    submodule = "release";
    args = {
      inherit namespace;
      image = {
        repository = "ghcr.io/0xerr0r/blocky";
        tag = "v0.36.0@sha256:191c0f1e688aa37698297ef4059e11a2b080299a878f5b31d6d32ace9d0c54b2";
        pullPolicy = "IfNotPresent";
      };
      port = 4000;
      replicas = 1;
      resources = {
        requests = {
          cpu = "50m";
          memory = "96Mi";
        };
        limits = {
          cpu = "500m";
          memory = "256Mi";
        };
      };
      config = {
        filename = "config.yml";
        mountPath = "/app";
      };
      values = {
        controllers.main.pod.annotations."${app}.${homelab.domain}/config-hash" = configHash;
        service.dns = {
          type = "LoadBalancer";
          annotations = kubenix.lib.serviceAnnotationFor app;
          ports = {
            dns = {
              enabled = true;
              protocol = "UDP";
              port = 53;
            };
            dnstcp = {
              enabled = true;
              protocol = "TCP";
              port = 53;
            };
          };
        };
      };
    };
  };
}
