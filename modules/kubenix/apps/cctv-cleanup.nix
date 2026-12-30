{ kubenix, homelab, ... }:

# Deletes camera recordings older than two weeks. It was a Hermes job until
# Hermes moved to the Oracle cluster; the recordings stay on the home CephFS.
let
  name = "cctv-cleanup";
  namespace = homelab.kubernetes.namespaces.applications;
  retentionDays = "14";
in
{
  kubernetes.resources.cronJobs.${name} = {
    metadata = { inherit name namespace; };
    spec = {
      schedule = "0 3 * * 0";
      timeZone = homelab.timeZone;
      concurrencyPolicy = "Forbid";
      jobTemplate.spec = {
        backoffLimit = 1;
        template.spec = {
          restartPolicy = "Never";
          # The recorder writes as 2002 and its folders are not group-writable.
          securityContext = {
            runAsUser = 2002;
            runAsGroup = 2002;
          };
          containers = [
            {
              inherit name;
              image = "busybox:1.36.1";
              command = [
                "sh"
                "-c"
                ''
                  find /cctv -mindepth 2 -maxdepth 2 -type d \
                    -name '20[0-9][0-9]-[0-9][0-9]-[0-9][0-9]' -mtime +${retentionDays} \
                    -print -exec rm -rf {} +
                ''
              ];
              resources = {
                requests = { cpu = "50m"; memory = "64Mi"; };
                limits = { cpu = "200m"; memory = "128Mi"; };
              };
              securityContext = {
                allowPrivilegeEscalation = false;
                capabilities.drop = [ "ALL" ];
              };
              volumeMounts = [
                { name = "shared"; mountPath = "/cctv"; subPath = "images/cctv"; }
              ];
            }
          ];
          volumes = [
            {
              name = "shared";
              persistentVolumeClaim.claimName = kubenix.lib.sharedStorage.rootPVC;
            }
          ];
        };
      };
    };
  };
}
