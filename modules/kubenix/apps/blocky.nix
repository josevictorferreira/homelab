{ lib
, kubenix
, homelab
, ...
}:

let
  namespace = homelab.kubernetes.namespaces.applications;
  app = "blocky";

  # Blocky reads its config only at start; hashing it into the pod template
  # rolls the pods whenever the config changes.
  blockyConfig = import ./blocky-config.enc.nix { inherit lib kubenix homelab; };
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
        tag = "v0.39.0@sha256:2cf3aef8dded3d5d834685641ed87858abdca5057d54e138a397a67897bfbdd2";
        pullPolicy = "IfNotPresent";
      };
      port = 4000;
      replicas = 3;
      resources = {
        requests = {
          cpu = "100m";
          memory = "128Mi";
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
        service.dot = {
          type = "LoadBalancer";
          annotations = kubenix.lib.serviceAnnotationFor app;
          ports = {
            dot = {
              enabled = true;
              protocol = "TCP";
              port = 853;
            };
          };
        };
      };
    };
  };
}
