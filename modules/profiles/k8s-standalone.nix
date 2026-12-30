{ lib
, config
, pkgs
, hostName
, hostConfig
, homelab
, ...
}:

# A self-contained single-node k3s cluster (used by lab-oci-bk). Deliberately
# separate from k8s-server/k8s-control-plane: no VIP, no haproxy/keepalived, its
# own token, so this node can never join the home cluster's etcd.
# Stock k3s networking: flannel, servicelb, traefik and local-path stay enabled.
# Manifests come from .k8s-oci via its own Flux (see
# .agents/features/0006-oci-cluster/plan.md).
let
  cfg = config.profiles."k8s-standalone";
  secretsFile = "${homelab.paths.secrets}/k8s-secrets.enc.yaml";
  manifestsDir = homelab.paths.manifestsOci;

  serverFlags = [
    "--cluster-init"
    "--write-kubeconfig-mode 0644"
    "--node-name=${hostName}"
    # The API is reached over Tailscale; the node keeps its cloud NIC address
    # as node-ip so flannel and servicelb use the plain interface.
    "--tls-san=${hostConfig.ipAddress}"
    "--tls-san=${hostName}"
    "--etcd-snapshot-schedule-cron='0 */12 * * *'"
    "--kubelet-arg=system-reserved=cpu=250m,memory=256Mi"
    "--kubelet-arg=kube-reserved=cpu=250m,memory=512Mi"
    # Offsite backups fill most of this disk; 5% is still about 10 GB.
    "--kubelet-arg=eviction-hard=memory.available<500Mi,nodefs.available<5%"
  ];

  volumesDir = "/var/lib/oci-volumes";
  dumpDir = "/var/backup/oci-cluster";
  hermesDir = "${volumesDir}/cephfs-shared-storage-root/hermes";

  # Runs before each restic snapshot: dump Postgres, copy Hermes' SQLite files
  # through SQLite (live files may be mid-write), then have tuwunel write a
  # managed backup through its admin room (as @conduit, which tuwunel honours
  # while the emergency password is set) and wait for it to land.
  backupPrepare = pkgs.writeShellScript "oci-cluster-backup-prepare" ''
    set -euo pipefail
    export PATH=${
      lib.makeBinPath [
        config.services.k3s.package
        pkgs.coreutils
        pkgs.curl
        pkgs.findutils
        pkgs.jq
        pkgs.sqlite
        pkgs.zstd
      ]
    }

    mkdir -p ${dumpDir}
    kubectl -n databases exec postgresql-0 -- pg_dumpall -U postgres \
      | zstd -q --rsyncable -o ${dumpDir}/postgres.sql.zst.tmp -f
    mv ${dumpDir}/postgres.sql.zst.tmp ${dumpDir}/postgres.sql.zst

    rm -rf ${dumpDir}/hermes-sqlite
    find ${hermesDir} -name '*.db' -type f -printf '%P\0' | while IFS= read -r -d "" db; do
      mkdir -p "${dumpDir}/hermes-sqlite/$(dirname "$db")"
      sqlite3 -readonly -cmd ".timeout 30000" "${hermesDir}/$db" \
        ".backup '${dumpDir}/hermes-sqlite/$db'" || echo "skipped unreadable database: $db" >&2
    done

    hs="http://$(kubectl -n apps get svc tuwunel -o jsonpath='{.spec.clusterIP}'):8008"
    token=$(jq -n --rawfile pw ${config.sops.secrets.tuwunel_emergency_password.path} \
        '{type:"m.login.password", identifier:{type:"m.id.user", user:"conduit"},
          password:($pw | rtrimstr("\n")), initial_device_display_name:"oci-cluster-backup"}' \
      | curl -sSf -m 60 -H 'Content-Type: application/json' --data-binary @- \
          "$hs/_matrix/client/v3/login" | jq -r .access_token)
    auth="Authorization: Bearer $token"
    trap 'curl -sS -m 30 -X POST -H "$auth" -d "{}" "$hs/_matrix/client/v3/logout" >/dev/null || true' EXIT
    room=$(curl -sSf -m 60 -H "$auth" \
      "$hs/_matrix/client/v3/directory/room/%23admins%3A${homelab.domain}" | jq -r .room_id)

    meta=${volumesDir}/tuwunel-data-v2/backups/meta
    before=$(ls "$meta" 2>/dev/null | sort -n | tail -1 || true)
    jq -n '{msgtype:"m.text", body:"!admin server backup-database"}' \
      | curl -sSf -m 60 -X PUT -H "$auth" -H 'Content-Type: application/json' --data-binary @- \
          "$hs/_matrix/client/v3/rooms/$room/send/m.room.message/backup-$(date +%s)" >/dev/null

    for _ in $(seq 1 180); do
      latest=$(ls "$meta" 2>/dev/null | sort -n | tail -1 || true)
      if [ -n "$latest" ] && [ "$latest" != "$before" ]; then
        echo "tuwunel backup $latest written"
        exit 0
      fi
      sleep 10
    done
    echo "tuwunel did not write a backup within 30 minutes" >&2
    exit 1
  '';
in
{
  options.profiles."k8s-standalone" = {
    enable = lib.mkEnableOption "Run a standalone single-node k3s cluster";
  };

  config = lib.mkIf cfg.enable {
    sops.secrets = {
      k3s_token_oci = {
        sopsFile = secretsFile;
        mode = "0400";
      };
      # Flux bootstrap: the same deploy key and SOPS age key as the home cluster.
      flux_system_secret = {
        sopsFile = secretsFile;
        path = "/var/lib/rancher/k3s/server/manifests/flux-system-secret.yaml";
        mode = "0400";
      };
      sops_age_secret = {
        sopsFile = secretsFile;
        path = "/var/lib/rancher/k3s/server/manifests/sops-age-secret.yaml";
        mode = "0400";
      };
    };

    services.k3s = {
      enable = true;
      role = "server";
      # Same minor as the home cluster (k8s-server.nix).
      package = pkgs.k3s_1_36;
      tokenFile = config.sops.secrets.k3s_token_oci.path;
      extraFlags = lib.concatStringsSep " " serverFlags;
      manifests = {
        flux-components = {
          enable = true;
          target = "gotk-components.yaml";
          source = "${manifestsDir}/flux-system/gotk-components.yaml";
        };
        flux-sync = {
          enable = true;
          target = "gotk-sync.yaml";
          source = "${manifestsDir}/flux-system/gotk-sync.yaml";
        };
      };
    };

    systemd.services.k3s.serviceConfig.TimeoutStopSec = "2min";

    environment.systemPackages = [ pkgs.fluxcd ];

    # The host firewall is on (oracle-a1.nix). tailscale0 is already trusted;
    # pod and flannel traffic must be too, or pods cannot reach the API/DNS.
    networking.firewall.trustedInterfaces = [
      "cni0"
      "flannel.1"
    ];

    # --- Daily backup of the cluster's data to OCI Object Storage ---
    # Bucket and S3 key: terraform/oci/config.nix (oci_cluster_backup). Tuwunel's
    # live RocksDB is never copied directly: tuwunel writes a consistent managed
    # backup first (database_backup_path in tuwunel-config.enc.nix), and only
    # that folder, the media files, the bridge volumes and a Postgres dump go up.
    sops.secrets = {
      tuwunel_emergency_password.sopsFile = secretsFile;
      oci_backup_s3_access_key = { };
      oci_backup_s3_secret_key = { };
      oci_backup_restic_password = { };
    };
    sops.templates."restic-oci-cluster.env".content = ''
      AWS_ACCESS_KEY_ID=${config.sops.placeholder.oci_backup_s3_access_key}
      AWS_SECRET_ACCESS_KEY=${config.sops.placeholder.oci_backup_s3_secret_key}
      AWS_DEFAULT_REGION=sa-saopaulo-1
    '';

    services.restic.backups.oci-cluster = {
      initialize = true;
      repository = "s3:https://grtbigkafp0i.compat.objectstorage.sa-saopaulo-1.oraclecloud.com/homelab-oci-cluster-backup";
      passwordFile = config.sops.secrets.oci_backup_restic_password.path;
      # OCI's S3 API rejects virtual-hosted bucket URLs with "Access Denied".
      extraOptions = [ "s3.bucket-lookup=path" ];
      environmentFile = config.sops.templates."restic-oci-cluster.env".path;
      paths = [
        "${volumesDir}/tuwunel-data-v2/backups"
        "${volumesDir}/tuwunel-data-v2/media"
        "${volumesDir}/mautrix-discord-v2"
        "${volumesDir}/mautrix-slack-v2"
        "${volumesDir}/mautrix-whatsapp"
        hermesDir
        dumpDir
      ];
      # Reinstallable or disposable; the databases go up as copies in dumpDir.
      exclude = [
        "${hermesDir}/**/*.db"
        "${hermesDir}/**/*.db-wal"
        "${hermesDir}/**/*.db-shm"
        "${hermesDir}/**/node_modules"
        "${hermesDir}/**/logs"
        "${hermesDir}/backups"
        "${hermesDir}/cache"
        "${hermesDir}/installs"
        "${hermesDir}/tmp"
        "*.corrupt*"
        "*.pre-prune-*"
      ];
      timerConfig = {
        OnCalendar = "04:30";
        RandomizedDelaySec = "15m";
        Persistent = true;
      };
      # Always Free object storage is 20 GB in total.
      pruneOpts = [
        "--keep-daily 7"
        "--keep-weekly 4"
      ];
      backupPrepareCommand = "${backupPrepare}";
    };
  };
}
