{ lib, homelab, ... }:

# Home module, rendered with the Oracle cluster settings (traefik ingress).
# Data lives in a fixed folder on the node (../_host-volume.nix) so it can be
# copied in before start. Live here since the 2026-12-19 cutover; the home
# module is kept at 0 replicas as the rollback copy, hence the force to 1.
{
  imports = [ ../../kubenix/apps/mautrix-discord.nix ];

  kubernetes.resources = lib.recursiveUpdate
    (import ../_host-volume.nix {
      inherit lib homelab;
      claim = "mautrix-discord-v2";
      size = "1Gi";
    })
    { deployments.mautrix-discord.spec.replicas = lib.mkForce 1; };
}
