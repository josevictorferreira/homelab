{ homelab, ... }:

# TEMPORARY (2026-12-19, .agents/features/0006-oci-cluster): keeps the Matrix
# volumes mounted read-only after tuwunel and the bridges are stopped, so their
# final state can be rsynced from the node to the Oracle cluster. Delete this
# file once the cutover is done.
let
  name = "matrix-migration-reader";
  namespace = homelab.kubernetes.namespaces.applications;
  claims = [
    "tuwunel-data-v2"
    "mautrix-discord-v2"
    "mautrix-slack-v2"
    "mautrix-whatsapp"
  ];
in
{
  kubernetes.resources.deployments.${name} = {
    metadata = { inherit name namespace; };
    spec = {
      replicas = 1;
      selector.matchLabels.app = name;
      template = {
        metadata.labels.app = name;
        spec = {
          containers = [
            {
              inherit name;
              image = "busybox:1.37";
              command = [ "sleep" "infinity" ];
              resources = {
                requests = { cpu = "50m"; memory = "16Mi"; };
                limits = { cpu = "50m"; memory = "32Mi"; };
              };
              volumeMounts = map
                (claim: {
                  name = claim;
                  mountPath = "/migrate/${claim}";
                  readOnly = true;
                })
                claims;
            }
          ];
          volumes = map
            (claim: {
              name = claim;
              persistentVolumeClaim = {
                claimName = claim;
                readOnly = true;
              };
            })
            claims;
        };
      };
    };
  };
}
