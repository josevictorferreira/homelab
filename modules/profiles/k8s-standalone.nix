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
    "--kubelet-arg=eviction-hard=memory.available<500Mi,nodefs.available<10%"
  ];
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
  };
}
