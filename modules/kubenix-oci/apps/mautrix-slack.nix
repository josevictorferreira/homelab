{ lib, homelab, ... }:

# Home module, rendered with the Oracle cluster settings (traefik ingress).
# Data lives in a fixed folder on the node (../_host-volume.nix) so it can be
# copied in before start. Held at 0 replicas until the cutover (plan.md
# phase 5); the home copy is the live one until then.
{
  imports = [ ../../kubenix/apps/mautrix-slack.nix ];

  kubernetes.resources = lib.recursiveUpdate
    (import ../_host-volume.nix {
      inherit lib homelab;
      claim = "mautrix-slack-v2";
      size = "1Gi";
    })
    { deployments.mautrix-slack.spec.replicas = lib.mkForce 0; };
}
