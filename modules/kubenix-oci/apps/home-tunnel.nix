{ homelab, ... }:

# Camofox and Loki have no login and the Proton Mail bridge is cluster-internal,
# so home does not publish them on the LAN.
# Hermes reaches them here through an SSH tunnel into sandbox-nix, under the
# same names as at home. Tailscale's subnet routers hide the client address,
# so an address-based rule at home could not tell this node from other devices.
let
  name = "home-tunnel";
  namespace = homelab.kubernetes.namespaces.applications;
  labels.app = name;

  camofoxPort = 9377;
  lokiPort = 3100;
  # The pod is not root, so the mail ports are unprivileged on this side.
  smtpPort = 1025;
  imapPort = 1143;
in
{
  kubernetes.resources = {
    deployments.${name} = {
      metadata = { inherit name namespace; };
      spec = {
        replicas = 1;
        selector.matchLabels = labels;
        template = {
          metadata = { inherit labels; };
          spec = {
            # The image's hermes user. fsGroup makes the 0440 key readable.
            securityContext = {
              runAsNonRoot = true;
              runAsUser = 10000;
              runAsGroup = 2002;
              fsGroup = 100;
            };
            containers = [
              {
                inherit name;
                # Same image as the gateway, which ships ssh: nothing extra to pull.
                image = "docker.io/nousresearch/hermes-agent:v1.1.2@sha256:9f8dd7b15c93167a77a9fc0b72eca822d1ff35c322f5cdd0381c3bb18ca3d312";
                # Exits when the link drops; the kubelet restarts it.
                command = [
                  "ssh"
                  "-N"
                  "-F"
                  "/dev/null"
                  "-i"
                  "/ssh/ssh-private-key"
                  "-o"
                  "BatchMode=yes"
                  # sandbox-nix generates new host keys on every start.
                  "-o"
                  "StrictHostKeyChecking=no"
                  "-o"
                  "UserKnownHostsFile=/dev/null"
                  "-o"
                  "ExitOnForwardFailure=yes"
                  "-o"
                  "ServerAliveInterval=15"
                  "-o"
                  "ServerAliveCountMax=3"
                  "-o"
                  "ConnectTimeout=10"
                  "-L"
                  "0.0.0.0:${toString camofoxPort}:camofox.apps.svc.cluster.local:${toString camofoxPort}"
                  "-L"
                  "0.0.0.0:${toString lokiPort}:loki.monitoring.svc.cluster.local:${toString lokiPort}"
                  "-L"
                  "0.0.0.0:${toString smtpPort}:protonmail-bridge.apps.svc.cluster.local:25"
                  "-L"
                  "0.0.0.0:${toString imapPort}:protonmail-bridge.apps.svc.cluster.local:143"
                  "hermes-agent@sandbox-nix"
                ];
                readinessProbe = {
                  tcpSocket.port = camofoxPort;
                  periodSeconds = 10;
                };
                resources = {
                  requests = { cpu = "10m"; memory = "16Mi"; };
                  limits = { memory = "64Mi"; };
                };
                securityContext = {
                  allowPrivilegeEscalation = false;
                  capabilities.drop = [ "ALL" ];
                };
                volumeMounts = [{ name = "ssh"; mountPath = "/ssh"; readOnly = true; }];
              }
            ];
            volumes = [
              {
                name = "ssh";
                secret = {
                  secretName = "hermes-agent-sandbox-nix-ssh";
                  defaultMode = 288; # 0440
                };
              }
            ];
          };
        };
      };
    };

    services = {
      camofox = {
        metadata = { name = "camofox"; inherit namespace; };
        spec = {
          selector = labels;
          ports = [{ name = "http"; port = camofoxPort; targetPort = camofoxPort; }];
        };
      };
      protonmail-bridge = {
        metadata = { name = "protonmail-bridge"; inherit namespace; };
        spec = {
          selector = labels;
          ports = [
            { name = "smtp"; port = 25; targetPort = smtpPort; }
            { name = "imap"; port = 143; targetPort = imapPort; }
          ];
        };
      };
      ${name} = {
        metadata = { inherit name namespace; };
        spec = {
          selector = labels;
          ports = [{ name = "loki"; port = lokiPort; targetPort = lokiPort; }];
        };
      };
      # Keeps loki.monitoring.svc.cluster.local working in the Hermes scripts.
      loki = {
        metadata = { name = "loki"; namespace = "monitoring"; };
        spec = {
          type = "ExternalName";
          externalName = "${name}.${namespace}.svc.cluster.local";
        };
      };
    };

    namespaces.monitoring = { };
  };
}
