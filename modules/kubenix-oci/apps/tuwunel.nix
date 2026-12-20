{ lib, homelab, ... }:

# Home module, rendered with the Oracle cluster settings (traefik ingress).
# Data lives in a fixed folder on the node (../_host-volume.nix) so it can be
# copied in before start. Live here since the 2026-12-19 cutover; the home
# module is kept at 0 replicas as the rollback copy, hence the force to 1.
{
  imports = [ ../../kubenix/apps/tuwunel.nix ];

  kubernetes.resources = lib.recursiveUpdate
    (import ../_host-volume.nix {
      inherit lib homelab;
      claim = "tuwunel-data-v2";
      size = "30Gi";
    })
    {
      deployments.tuwunel.spec.replicas = lib.mkForce 1;
      # The home module points its Service at this node; here it serves the pod.
      services.tuwunel.spec.selector.app = "tuwunel";
      endpointSlices = lib.mkForce { };
    };
}
