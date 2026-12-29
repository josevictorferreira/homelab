{ lib, homelab, kubenix, ... }:

# Two-way sync of the shared folders that both home apps and Hermes on the
# Oracle node use. Rendered for both clusters: home dials out to Oracle over
# Tailscale, so nothing is published at home.
#
# Each side creates its own key on first start and prints its device ID. The
# IDs are public; pairing needs both of them in `deviceIds`.
let
  name = "syncthing";
  namespace = homelab.kubernetes.namespaces.applications;
  labels.app = name;
  isOci = homelab ? kubernetesHome;

  port = 22000;
  oracleAddress = "100.104.138.109";

  deviceIds = {
    home = "XYDY4XP-Z5T2IRY-H36PPNW-JDVCRKY-VF2JXSM-3ORUDFG-RERBU3Y-W4GGOA2";
    oracle = "KQMCG3Z-N5DGT6H-HOYMQ2X-KGEEF2H-YLR6GED-QDYQN3Z-BXWWNSZ-AV62UQ5";
  };

  folders = [
    "notetaking"
    "personal-finances"
    "mel-dynamica"
    "books"
    "3d-models"
  ];

  # Journals of an open SQLite file must not travel without their database.
  ignores = lib.concatStringsSep "\n" [
    ".codegraph"
    "*.db-wal"
    "*.db-shm"
    "*.db-journal"
  ];

  # Stop receiving before the disk is in trouble: Oracle's kubelet evicts pods
  # below 10% free, Ceph at home stops all writes at 5%.
  minDiskFreePercent = if isOci then 12 else 7;

  device = id: deviceName: address:
    lib.optionalString (id != "") ''
      <device id="${id}" name="${deviceName}" compression="metadata">
        <address>${address}</address>
      </device>
    '';

  # Writers on other nodes trigger no inotify event on CephFS, hence the rescan
  # every minute. ignorePerms keeps new files group-writable through the umask.
  # Replaced and deleted files are kept for 30 days outside the folder.
  folder = path: ''
    <folder id="${path}" label="${path}" path="/shared/${path}" type="sendreceive" rescanIntervalS="60" fsWatcherEnabled="true" ignorePerms="true">
      ${lib.concatMapStringsSep "\n" (id: ''<device id="${id}"></device>'')
        (lib.filter (id: id != "") (lib.attrValues deviceIds))}
      <minDiskFree unit="%">${toString minDiskFreePercent}</minDiskFree>
      <versioning type="trashcan">
        <param key="cleanoutDays" val="30"></param>
        <cleanupIntervalS>3600</cleanupIntervalS>
        <fsPath>/state/versions/${path}</fsPath>
        <fsType>basic</fsType>
      </versioning>
    </folder>
  '';

  isPaired = deviceIds.home != "" && deviceIds.oracle != "";

  # The GUI only listens inside the pod. Its API key is new on every start.
  configXml = ''
    <configuration version="52">
      ${device deviceIds.home "home" "dynamic"}
      ${device deviceIds.oracle "oracle" "tcp://${oracleAddress}:${toString port}"}
      ${lib.optionalString isPaired (lib.concatMapStrings folder folders)}
      <gui enabled="true" tls="false">
        <address>127.0.0.1:8384</address>
      </gui>
      <options>
        <listenAddress>tcp://0.0.0.0:${toString port}</listenAddress>
        <globalAnnounceEnabled>false</globalAnnounceEnabled>
        <localAnnounceEnabled>false</localAnnounceEnabled>
        <relaysEnabled>false</relaysEnabled>
        <natEnabled>false</natEnabled>
        <startBrowser>false</startBrowser>
        <urAccepted>-1</urAccepted>
        <crashReportingEnabled>false</crashReportingEnabled>
        <autoUpgradeIntervalH>0</autoUpgradeIntervalH>
        <stunKeepaliveStartS>0</stunKeepaliveStartS>
      </options>
    </configuration>
  '';

  startScript = ''
    set -eu
    umask 0002
    [ -f /state/cert.pem ] || syncthing generate --home=/state
    cp /config/config.xml /state/config.xml
    for folder in ${lib.concatStringsSep " " folders}; do
      cmp -s /config/stignore "/shared/$folder/.stignore" || cp /config/stignore "/shared/$folder/.stignore"
    done
    head -c 16 /dev/urandom | md5sum | cut -d' ' -f1 > /state/api-key
    export STGUIAPIKEY="$(cat /state/api-key)"
    echo "device id: $(syncthing device-id --home=/state)"
    exec syncthing serve --home=/state --no-browser --no-restart
  '';

  configData = {
    "config.xml" = configXml;
    stignore = ignores + "\n";
    "start.sh" = startScript;
  };
in
{
  kubernetes.resources = {
    configMaps.${name} = {
      metadata = { inherit name namespace; };
      data = configData;
    };

    persistentVolumeClaims."${name}-state" = {
      metadata = { name = "${name}-state"; inherit namespace; };
      spec = {
        accessModes = [ "ReadWriteOnce" ];
        storageClassName = kubenix.lib.defaultStorageClass;
        resources.requests.storage = "5Gi";
      };
    };

    deployments.${name} = {
      metadata = { inherit name namespace; };
      spec = {
        replicas = 1;
        # Never two pods on the state volume.
        strategy = {
          type = "RollingUpdate";
          rollingUpdate = { maxSurge = 0; maxUnavailable = 1; };
        };
        selector.matchLabels = labels;
        template = {
          metadata = {
            inherit labels;
            annotations."checksum/config" = builtins.hashString "sha256" (builtins.toJSON configData);
          };
          spec = {
            # Same identity as Hermes. fsGroup must be 100, see hermes-agent.nix.
            securityContext = {
              runAsNonRoot = true;
              runAsUser = 10000;
              runAsGroup = 2002;
              fsGroup = 100;
              fsGroupChangePolicy = "OnRootMismatch";
            };
            containers = [
              {
                inherit name;
                image = "docker.io/syncthing/syncthing:2.2.0@sha256:49a99e4b6c1304ecd7b726a0fc04c6481a51aa47b5b1cecfb7b595f2ef4f9078";
                command = [ "sh" "/config/start.sh" ];
                ports = [{ name = "sync"; containerPort = port; }];
                readinessProbe = {
                  exec.command = [ "curl" "-fsS" "-m" "5" "-o" "/dev/null" "http://127.0.0.1:8384/rest/noauth/health" ];
                  periodSeconds = 30;
                  timeoutSeconds = 10;
                };
                resources = {
                  requests = { cpu = "50m"; memory = "128Mi"; };
                  limits = { cpu = "500m"; memory = "512Mi"; };
                };
                securityContext = {
                  allowPrivilegeEscalation = false;
                  capabilities.drop = [ "ALL" ];
                };
                volumeMounts = [
                  { name = "config"; mountPath = "/config"; readOnly = true; }
                  { name = "state"; mountPath = "/state"; }
                ] ++ map (path: {
                  name = "shared";
                  mountPath = "/shared/${path}";
                  subPath = path;
                }) folders;
              }
            ];
            volumes = [
              { name = "config"; configMap.name = name; }
              { name = "state"; persistentVolumeClaim.claimName = "${name}-state"; }
              { name = "shared"; persistentVolumeClaim.claimName = kubenix.lib.sharedStorage.rootPVC; }
            ];
          };
        };
      };
    };
  } // lib.optionalAttrs isOci {
    services.${name} = {
      metadata = { inherit name namespace; };
      spec = {
        type = "LoadBalancer";
        selector = labels;
        ports = [{ name = "sync"; inherit port; targetPort = port; }];
      };
    };
  };
}
