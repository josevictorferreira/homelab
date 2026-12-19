{ lib, ... }:

let
  filterByRoles =
    hosts: role: (lib.attrsets.filterAttrs (_: value: builtins.elem role value.roles) hosts);
in
rec {
  hosts = {
    lab-pi-bk = {
      ipAddress = "10.10.10.209";
      system = "aarch64-linux";
      machine = "raspberry-pi-4b";
      interface = "end0";
      mac = "DC:A6:32:BD:01:4C";
      # 15 GiB SD-card root shared by /nix/store and containerd: the worker
      # default imagefs thresholds (10%/15% ≈ 1.5–2.2 GiB) leave no headroom and
      # loop eviction → image GC → 20-min re-pull of valoris-backend.
      kubeletEviction = {
        hard = "memory.available<500Mi,imagefs.available<3%,nodefs.available<3%";
        soft = "memory.available<750Mi,imagefs.available<6%,nodefs.available<6%";
      };
      # Third etcd member so lab-alpha-cp could leave the
      # control plane; etcd-only keeps the apiserver off its 3.7 GiB of RAM.
      etcdOnly = true;
      roles = [
        "nixos-server"
        "system-admin"
        "backup-server"
        "tailscale"
        "k8s-server"
        "k8s-control-plane"
      ];
    };
    lab-oci-bk = {
      # Tailscale IP — the node is off-LAN and only reachable through the tailnet
      # (public SSH is closed; use a subnet router as jump host from the LAN).
      ipAddress = "100.104.138.109";
      system = "aarch64-linux";
      machine = "oracle-a1";
      interface = "enp0s6";
      mac = "02:00:17:00:4E:D5";
      staticNetwork = false;
      roles = [
        "nixos-server"
        "system-admin"
        "tailscale"
        "offsite-backup"
        # Separate single-node k3s cluster (Matrix + Blocky), not part of home.
        "k8s-standalone"
      ];
    };
    lab-alpha-cp = {
      ipAddress = "10.10.10.200";
      system = "x86_64-linux";
      machine = "intel-nuc-gk3v";
      interface = "enp1s0";
      mac = "68:1D:EF:30:C1:03";
      storageNetwork = {
        ipAddress = "10.10.20.200";
        mac = "00:E0:4C:68:07:9A";
      };
      disks = [
        "/dev/disk/by-partlabel/CEPH_OSD_SATA"
      ];
      # Not a control plane: the dead cooler and the root disk shared by etcd
      # and the (now removed) osd.2 made it the cluster's weakest etcd member.
      roles = [
        "nixos-server"
        "system-admin"
        "k8s-server"
        "k8s-storage"
        "k8s-worker"
        "tailscale"
        "tailscale-router"
      ];
    };
    lab-beta-cp = {
      ipAddress = "10.10.10.201";
      system = "x86_64-linux";
      machine = "intel-nuc-t9plus";
      interface = "enp1s0";
      mac = "68:1D:EF:3B:71:4E";
      storageNetwork = {
        ipAddress = "10.10.20.201";
        mac = "00:E0:4C:68:07:7C";
      };
      disks = [
        "/dev/disk/by-partlabel/CEPH_OSD_NVME"
      ];
      roles = [
        "nixos-server"
        "system-admin"
        "k8s-server"
        "k8s-storage"
        "k8s-control-plane"
        "tailscale"
        "tailscale-router"
      ];
    };
    lab-gamma-wk = {
      ipAddress = "10.10.10.202";
      system = "x86_64-linux";
      machine = "intel-nuc-gk3v";
      interface = "enp1s0";
      mac = "68:1D:EF:3E:30:37";
      storageNetwork = {
        ipAddress = "10.10.20.202";
        mac = "00:E0:4C:68:09:01";
      };
      # Only the Kingston A400 added 2026-10-27. The old CEPH_OSD_NVME partition on
      # the boot SSD stays unused: it and the HDD corrupted RocksDB twice after
      # unclean resets (osd.5 2026-09-15, osd.3 2026-10-01).
      disks = [
        "/dev/disk/by-partlabel/CEPH_OSD_SATA"
      ];
      roles = [
        "nixos-server"
        "system-admin"
        "k8s-server"
        "k8s-storage"
        "k8s-worker"
        "tailscale"
      ];
    };
    lab-delta-cp = {
      ipAddress = "10.10.10.203";
      system = "x86_64-linux";
      machine = "amd-ryzen-beelink-eqr5";
      interface = "enp1s0";
      mac = "B0:41:6F:16:1F:72";
      storageNetwork = {
        ipAddress = "10.10.20.203";
        mac = "00:E0:4C:68:09:AB";
      };
      disks = [
        "/dev/disk/by-partlabel/CEPH_OSD_NVME"
      ];
      roles = [
        "nixos-server"
        "system-admin"
        "k8s-server"
        "k8s-storage"
        "k8s-control-plane"
        "amd-gpu"
        "tailscale"
      ];
    };
  };

  groups = [
    "k8s-control-plane"
    "k8s-worker"
    "k8s-server"
    "k8s-storage"
    "backup-server"
    "nixos-server"
    "amd-gpu"
  ];

  group = lib.listToAttrs (
    map
      (role: {
        name = role;
        value = rec {
          configs = filterByRoles hosts role;
          names = lib.attrNames configs;
        };
      })
      groups
  );
}
