{ lib
, kubenix
, homelab
, ...
}:

# Rendered for both clusters (modules/kubenix-oci imports this file). Home
# services resolve to the home ingress. Names in kubernetesOci.hostedNames
# resolve to the Oracle node only in the Oracle Blocky: LAN clients without
# Tailscale cannot reach that address, so the home Blocky keeps sending them
# to the home ingress, which proxies those names to Oracle.
let
  namespace = homelab.kubernetes.namespaces.applications;

  home = homelab.kubernetesHome or homelab.kubernetes;
  oci = homelab.kubernetesOci;
  isOci = homelab ? kubernetesHome;

  dnsHosts = lib.mapAttrsToList
    (
      serviceName: _ipAddress:
        "${kubenix.lib.domainFor serviceName} = ${home.loadBalancer.address}"
    )
    home.loadBalancer.services;

  ociHosts = builtins.listToAttrs (map
    (name: {
      name = kubenix.lib.domainFor name;
      value = oci.loadBalancer.address;
    })
    oci.hostedNames);

  # MagicDNS suffix for Tailscale - forward to unbound on subnet routers
  magicDnsSuffix = "tail96fefe.ts.net";

  blockyConfig = {
    upstreams = {
      groups = {
        default = homelab.dnsServers;
      };
      strategy = "parallel_best";
    };

    # Conditional forwarding for Tailscale MagicDNS zone
    # Forwards to unbound on alpha+beta (port 1053) which proxies to 100.100.100.100
    # The Oracle node runs tailscaled itself, so it asks MagicDNS directly.
    conditional = {
      fallbackUpstream = false;
      mapping = {
        "${magicDnsSuffix}" =
          if isOci then "100.100.100.100" else "tcp+udp:10.10.10.200:1053,tcp+udp:10.10.10.201:1053";
      };
    };

    # filterUnmappedTypes must stay false: the mapping below covers the whole
    # domain (and its subdomains), so filtering would blackhole every non-A/AAAA
    # type under it -- including the _acme-challenge TXT records cert-manager
    # self-checks during DNS-01, which silently blocks wildcard renewal.
    customDNS = {
      customTTL = "1h";
      filterUnmappedTypes = false;
      mapping =
        builtins.listToAttrs
          (
            map
              (
                entry:
                let
                  parts = lib.splitString " = " entry;
                in
                {
                  name = builtins.head parts;
                  value = builtins.elemAt parts 1;
                }
              )
              dnsHosts
          )
        // {
          "${homelab.domain}" = home.loadBalancer.address;
        }
        // lib.optionalAttrs isOci ociHosts;
    };

    blocking = {
      denylists = {
        ads = [
          "https://raw.githubusercontent.com/hagezi/dns-blocklists/main/wildcard/pro.plus.txt"
        ];
      };
      clientGroupsBlock = {
        default = [ "ads" ];
      };
      blockType = "zeroIp";
      blockTTL = "1m";
    };

    prometheus = {
      enable = true;
      path = "/metrics";
    };

    caching = {
      minTime = "5m";
      maxTime = "30m";
      prefetching = true;
    };

    log = {
      level = "info";
      format = "text";
      timestamp = true;
    };

    fqdnOnly.enable = true;
  }
  # Shared cache between the home replicas; the single Oracle replica has none.
  // lib.optionalAttrs (!isOci) {
    redis = {
      address = "redis-headless:6379";
      password = kubenix.lib.secretsFor "redis_password";
      database = 1;
      required = false;
    };
  };
  blockyConfigYaml = kubenix.lib.toYamlStr blockyConfig;
in
{
  kubernetes = {
    resources = {
      configMaps."blocky" = {
        metadata = {
          inherit namespace;
        };
        data."config.yml" = blockyConfigYaml;
      };
    };
  };
}
