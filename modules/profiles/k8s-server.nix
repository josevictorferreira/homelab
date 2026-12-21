{ lib
, config
, pkgs
, homelab
, ...
}:

let
  cfg = config.profiles."k8s-server";
  usersConfig = homelab.users;
  secretsPath = homelab.paths.secrets;
  username = config.users.users.${usersConfig.admin.username}.name;
in
{
  options.profiles."k8s-server" = {
    enable = lib.mkEnableOption "Enable the node to be a Kubernetes server node";
  };

  config = lib.mkIf cfg.enable {
    sops.secrets.k3s_token = {
      sopsFile = "${secretsPath}/k8s-secrets.enc.yaml";
      owner = username;
      mode = "0400";
    };

    environment.systemPackages = with pkgs; [
      cilium-cli
      fluxcd
      iptables
      bpftools
      vals
      util-linux

      (writeShellScriptBin "nuke-k3s" ''
        if [ "$EUID" -ne 0 ] ; then
          echo "Please run as root"
          exit 1
        fi
        read -r -p 'Nuke k3s?, confirm with yes (y/N): ' choice
        case "$choice" in
          y|Y|yes|Yes) echo "nuke k3s...";;
          *) exit 0;;
        esac
        /run/current-system/sw/bin/k3s-killall.sh
        systemctl disable k3s
        KUBELET_PATH=$(mount | grep kubelet | cut -d' ' -f3);
        if [ -n "$KUBELET_PATH" ]; then umount "$KUBELET_PATH"; fi
        sleep 2
        rm -rf /etc/rancher/{k3s,node}
        rm -rf /var/lib/{rancher/k3s,kubelet,longhorn,etcd,cni}
        if [ -d /opt/k3s/data/temp ]; then
          rm -rf /opt/k3s/data/temp/*
        fi
        sync
        echo -e "\n => reboot now to complete k3s cleanup!"
        sleep 3
        reboot
      '')
    ];

    boot.kernelModules = [
      "br_netfilter"
      "nft-expr-counter"
      "iptable_nat"
      "iptable_filter"
      "nft_counter"
      "ip6_tables"
      "ip6table_mangle"
      "ip6table_raw"
      "ip6table_filter"
      "ip_conntrack"
      "ip_vs"
      "ip_vs_rr"
      "ip_vs_wrr"
      "ip_vs_sh"
    ];

    boot.kernel.sysctl = {
      "fs.inotify.max_user_instances" = 8192;
      "fs.inotify.max_user_watches" = 524288;
      # Tailscale >= 1.98 forces net.ipv4.conf.all.src_valid_mark=1 for its
      # connmark rp_filter workaround. The reverse-path check then reuses
      # Cilium's proxy mark, which routes via table 2004 where every address is
      # local, so packets to and from the ingress Envoy are dropped as martians:
      # LAN clients on the NIC and, since Cilium 1.20, replies from pods on the
      # same node on their lxc* interfaces. Accepting local-looking sources on
      # every interface lets that check pass whatever tailscaled sets.
      "net.ipv4.conf.all.accept_local" = 1;
    };

    networking = {
      enableIPv6 = true;
      nat = {
        enable = true;
        enableIPv6 = true;
      };
      firewall = {
        trustedInterfaces = [
          "cilium_host"
          "cilium_net"
        ];
        allowedTCPPorts = [
          443
          2379
          2380
          4240
          6443
          6444
          8472
          10250
          2049 # # NFS
        ];
        allowedUDPPorts = [
          2049 # # NFS
          8472
          51820
          51821
        ];
      };
    };
    # Matrix runs on the Oracle cluster; the home ingress reaches it through an
    # EndpointSlice on the node's tailnet IP. Cilium marks ingress Envoy traffic
    # with identity 8 = 0x80000, which is exactly Tailscale's "bypass" fwmark,
    # so those packets skip table 52 and leave via the LAN gateway (timeout).
    # A main-table route sends them through tailscale0 anyway. tailscale0 is
    # recreated with tailscaled, hence PartOf.
    systemd.services.oci-tailnet-route =
      let
        ociAddress = homelab.kubernetesOci.loadBalancer.address;
      in
      {
        description = "Route the Oracle node's tailnet IP via tailscale0 in the main table";
        after = [ "tailscaled.service" ];
        partOf = [ "tailscaled.service" ];
        wantedBy = [ "multi-user.target" "tailscaled.service" ];
        path = [ pkgs.iproute2 ];
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
        };
        # At boot tailscale0 exists before it is up, and the route is refused
        # with "Device for nexthop is not up", so retry the route itself.
        script = ''
          for _ in $(seq 1 120); do
            ip route replace ${ociAddress}/32 dev tailscale0 2>/dev/null && exit 0
            sleep 1
          done
          ip route replace ${ociAddress}/32 dev tailscale0
        '';
      };

    # Pin the k3s minor explicitly. Kubernetes only supports moving one minor at
    # a time, and the default `pkgs.k3s` jumps whenever nixpkgs moves (26.05
    # ships 1.35). Bump this one step at a time, servers first.
    services.k3s.package = pkgs.k3s_1_36;

    services.k3s.extraFlags = lib.mkDefault (toString [
      "--kubelet-arg=system-reserved=cpu=250m,memory=256Mi"
      "--kubelet-arg=kube-reserved=cpu=500m,memory=512Mi"
      "--kubelet-arg=eviction-hard=memory.available<500Mi,nodefs.available<10%"
    ]);
  };
}
