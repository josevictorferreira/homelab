{ lib, kubenix, homelab, ... }:

# Home module, rendered with the Oracle cluster settings. At 0 until the
# cutover: two gateways would both answer on Matrix.
# The shared claim is a plain folder on the node here. It holds hermes/ plus the
# synced shared folders; images/ stays home and is empty on this side.
let
  sharedClaim = kubenix.lib.sharedStorage.rootPVC;
  hostVolume = claim: size: import ../_host-volume.nix { inherit lib homelab claim size; };
in
{
  imports = [ ../../kubenix/apps/hermes-agent.nix ];

  kubernetes.resources = lib.foldl' lib.recursiveUpdate { } [
    (hostVolume sharedClaim "30Gi")
    (hostVolume "hermes-agent-local" "20Gi")
    {
      persistentVolumeClaims.${sharedClaim} = {
        metadata.namespace = homelab.kubernetes.namespaces.applications;
        spec = {
          accessModes = [ "ReadWriteOnce" ];
          resources.requests.storage = "30Gi";
        };
      };
      deployments.hermes-agent-gateway.spec = {
        replicas = lib.mkForce 0;
        template.spec = {
          containers.gateway-multiplex = {
            env.KUBECONFIG.value = "/etc/hermes/home-kube/config";
            volumeMounts."/etc/hermes/home-kube" = {
              name = "home-kubeconfig";
              readOnly = true;
            };
          };
          volumes.home-kubeconfig.secret = {
            secretName = "hermes-agent-home-kubeconfig";
            defaultMode = 288; # 0440
          };
        };
      };
      services.hermes-agent-gateway.spec.type = lib.mkForce "LoadBalancer";
    }
  ];
}
