# A PersistentVolume backed by a fixed folder on the Oracle node, pre-bound to
# the given claim. Data can be copied into /var/lib/oci-volumes/<claim> before
# the app starts (local-path only creates its folder when a pod first mounts).
{ lib, homelab, claim, size }:

let
  namespace = homelab.kubernetes.namespaces.applications;
  pvName = "oci-${claim}";
in
{
  persistentVolumes.${pvName} = {
    metadata.name = pvName;
    spec = {
      capacity.storage = size;
      accessModes = [ "ReadWriteOnce" ];
      persistentVolumeReclaimPolicy = "Retain";
      storageClassName = "";
      claimRef = {
        name = claim;
        inherit namespace;
      };
      hostPath = {
        path = "/var/lib/oci-volumes/${claim}";
        type = "DirectoryOrCreate";
      };
    };
  };

  persistentVolumeClaims.${claim}.spec = {
    storageClassName = lib.mkForce "";
    volumeName = pvName;
  };
}
