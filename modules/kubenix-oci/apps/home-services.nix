{ homelab, ... }:

# Home services that Hermes calls by their in-cluster name. The same names
# resolve here and forward to the home load balancer over the Tailscale subnet
# route; they stop answering while home is off.
let
  namespace = homelab.kubernetes.namespaces.applications;
  homeAddresses = homelab.kubernetesHome.loadBalancer.services;

  homeService = name: port: {
    services.${name} = {
      metadata = { inherit name namespace; };
      spec.ports = [{ name = "main"; inherit port; targetPort = port; }];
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
      ports = [{ name = "main"; inherit port; protocol = "TCP"; }];
      endpoints = [{ addresses = [ homeAddresses.${name} ]; }];
    };
  };

  sandbox = homeService "sandbox-nix" 22;
  readeck = homeService "readeck" 8000;
in
{
  kubernetes.resources = {
    services = sandbox.services // readeck.services;
    endpointSlices = sandbox.endpointSlices // readeck.endpointSlices;
  };
}
