# Separate single-node k3s cluster on lab-oci-bk (Oracle A1, tailnet only).
# Stock k3s: servicelb exposes LoadBalancer services on the node, traefik is the
# ingress, local-path is the storage. Every "load balancer" address is the
# node's Tailscale IP. See .agents/features/0006-oci-cluster/plan.md.
let
  nodeAddress = "100.104.138.109";
in
{
  vipAddress = nodeAddress;

  version = "1.32";

  storageClass = "local-path";
  ingressClass = "traefik";

  loadBalancer = {
    address = nodeAddress;
    range = {
      start = nodeAddress;
      stop = nodeAddress;
    };
    services = {
      blocky = nodeAddress;
      tuwunel = nodeAddress;
      sable = nodeAddress;
      velox = nodeAddress;
      hindsight-api = nodeAddress;
      hindsight-cp = nodeAddress;
    };
  };

  # Both Blockys resolve these subdomains to this node (blocky-config.enc.nix).
  hostedNames = [
    "matrix"
    "sable"
  ];

  databases = {
    postgres = [
      "mautrix_slack_v2"
      "mautrix_discord_v2"
      "mautrix_whatsapp_v2"
    ];
  };

  namespaces = {
    certificate = "cert-manager";
    applications = "apps";
    databases = "databases";
  };
}
