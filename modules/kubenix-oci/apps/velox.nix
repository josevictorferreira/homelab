{ homelab, ... }:

# Home module, rendered with the Oracle cluster settings.
let
  namespace = homelab.kubernetes.namespaces.applications;
in
{
  imports = [ ../../kubenix/apps/velox.nix ];

  # For the home cluster, over Tailscale. Sable already holds the node's 8080.
  kubernetes.resources.services.velox-tailnet = {
    metadata = {
      name = "velox-tailnet";
      inherit namespace;
    };
    spec = {
      type = "LoadBalancer";
      selector."app.kubernetes.io/name" = "velox";
      ports = [
        {
          name = "http";
          port = 8180;
          targetPort = 8080;
        }
      ];
    };
  };
}
