# Keeps an app's in-cluster name working at home after it moved to the Oracle
# cluster: a Service without a selector, and the EndpointSlice that sends it to
# the Oracle node. `ports` is a list of { name, port, targetPort }.
{ kubenix, homelab, name, ports, loadBalancer ? false }:

let
  namespace = homelab.kubernetes.namespaces.applications;
in
{
  services.${name} = {
    metadata = {
      inherit name namespace;
      annotations = if loadBalancer then kubenix.lib.serviceAnnotationFor name else { };
    };
    spec = {
      type = if loadBalancer then "LoadBalancer" else "ClusterIP";
      inherit ports;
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
    ports = map (p: { inherit (p) name; port = p.targetPort; protocol = "TCP"; }) ports;
    endpoints = [ { addresses = [ homelab.kubernetesOci.loadBalancer.address ]; } ];
  };
}
