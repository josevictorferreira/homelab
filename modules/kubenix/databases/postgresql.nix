{ kubenix, homelab, ... }:

# Production CNPG cluster. Data arrives via a rate-limited pg_dumpall restore
# from the workstation (see .agents/features/0002-postgres-operator-refactory/status.md,
# 2026-09-16), not via bootstrap.initdb.import: on this storage the import job's
# unthrottled I/O stalled etcd. Backups and Database CRs live in
# _postgresql-backups.nix and are enabled after the data is verified.
let
  namespace = homelab.kubernetes.namespaces.databases;
  name = "postgresql";
  pg = import ./_postgresql-lib.nix;
in
{
  kubernetes.resources.cluster.${name} = {
    metadata = {
      inherit name namespace;
    };
    spec = {
      instances = 1;
      imageName = pg.image;
      imagePullSecrets = [ { name = "ghcr-registry-secret"; } ];
      enableSuperuserAccess = true;
      superuserSecret.name = "postgresql-superuser";
      inherit (pg) resources;
      # Grown from 40Gi on 2026-12-06: data volume filled (ENOSPC on postmaster.pid);
      # kept to +5Gi while Ceph OSDs sit near backfillfull (~94%).
      # Grown to 55Gi on 2026-12-19: full again, checkpoints failing; Ceph space
      # freed by deleting unreferenced valoris-s3 images.
      storage = pg.storage // { size = "55Gi"; };
      # Grown from 8Gi on 2026-10-05, to 16Gi on 2026-10-21 and to 24Gi on
      # 2026-11-17: WAL filled up while archiving to the Pi failed, and CNPG
      # refuses to start PostgreSQL without WAL free space (the PVC then has to
      # be patched by hand).
      walStorage = pg.walStorage // { size = "24Gi"; };
      postgresql = pg.postgresql // {
        parameters = pg.postgresql.parameters // {
          # Bulk restore: fewer checkpoints while data streams in.
          max_wal_size = "4GB";
        };
      };
      bootstrap.initdb.dataChecksums = true;
      plugins = [
        {
          name = "barman-cloud.cloudnative-pg.io";
          # Disabled 2026-11-17: the Pi has been off the network since 2026-11-12
          # and WAL filled the volume. Both must be false (CNPG calls ArchiveWAL
          # on any enabled plugin). Set both back to true once the Pi and MinIO
          # are up, then take a fresh base backup.
          enabled = false;
          isWALArchiver = false;
          parameters.barmanObjectName = "pi-minio";
        }
      ];

      # The Debian PostgreSQL 18 build raised SIGILL (invalid opcode inside the
      # postgres binary) on the Celeron N5105 nodes (no AVX) during the 2026-09-16
      # restore. Keep the instance on the AVX2-capable nodes.
      affinity.nodeAffinity.requiredDuringSchedulingIgnoredDuringExecution.nodeSelectorTerms = [
        {
          matchExpressions = [
            {
              key = "kubernetes.io/hostname";
              operator = "In";
              values = [ "lab-beta-cp" "lab-delta-cp" ];
            }
          ];
        }
      ];

      managed.services.additional = [
        {
          selectorType = "rw";
          serviceTemplate = {
            metadata = {
              name = "${name}-lb";
              annotations = kubenix.lib.serviceAnnotationFor name;
            };
            spec.type = "LoadBalancer";
          };
        }
      ];
    };
  };
}
