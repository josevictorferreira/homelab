{ homelab, ... }:

# Home module, rendered with the Oracle cluster settings. At 0 until the
# cutover: the OAuth refresh tokens may only be used by one running agent.
let
  namespace = homelab.kubernetes.namespaces.applications;
in
{
  imports = [ ../../kubenix/apps/velox.nix ];

  submodules.instances.velox.args = {
    replicas = 0;
    values.service.main.type = "ClusterIP";
  };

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
