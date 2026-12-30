{ lib, kubenix, homelab, ... }:

let
  app = "velox";
  namespace = homelab.kubernetes.namespaces.applications;
  port = 8080;
  secretName = "${app}-config";
  # Runs on the Oracle cluster since 2026-12-29 (.agents/features/0007-hermes-oci).
  # Home keeps it at 0 for rollback and forwards the Service to the Oracle node.
  isOci = homelab ? kubernetesHome;
  # The Oracle node is aarch64 and the images are published per architecture.
  imageTag = if isOci then "arm64" else "latest";

  # Velox refuses to start on an unknown key, a bad base_url, or a combo target
  # that names an undeclared model, so a typo here fails the pod immediately
  # rather than degrading at request time.
  #
  # This file holds no credentials by design: every *_env key names an
  # environment variable supplied by the ${secretName} Secret. That is why this
  # is a plain ConfigMap and not a .enc.nix file.
  #
  # The TOML lives alongside this module; it mirrors the tested
  # examples/omniroute-port.toml in the Velox repo.
  veloxConfig = builtins.readFile ./velox.toml;

  # A subPath-mounted ConfigMap is never refreshed by the kubelet, and a
  # ConfigMap-only change leaves the Deployment spec untouched, so Flux would
  # apply the new config while the running pod keeps the old one indefinitely
  # (see apps/AGENTS.md). Hashing the content into a pod annotation makes any
  # config edit roll the Deployment.
  configHash = builtins.hashString "sha256" veloxConfig;

  # --- OAuth credential agent sidecar ---------------------------------------
  #
  # velox-oauth-agent owns the OAuth flow and refresh for the subscription
  # providers (see docs/oauth-operator-runbook.md in the velox repo). It runs
  # as a second container in this pod, publishing access-token and metadata
  # files into the shared oauth-runtime emptyDir; Velox mounts that dir
  # read-only and re-reads it at dispatch.
  #
  # The agent config ships with ZERO credentials: the sidecar starts, serves
  # health, and does nothing until the operator adds an approved
  # [credentials.*] entry (Milestone-0 authorization prerequisites) and logs
  # in from a workstation. Enable a provider in velox.toml only after login —
  # Velox fails startup on a missing credential_file.
  agentApp = "velox-oauth-agent";
  agentPort = 8081;
  oauthStateSecret = "velox-oauth-state";

  # NOTE: the durable-state Secret ${oauthStateSecret} is deliberately NOT a
  # kubenix resource. The agent writes it with resourceVersion
  # compare-and-swap; a GitOps-managed Secret would fight those writes on
  # every reconcile. Bootstrap it manually per the runbook:
  #   kubectl -n ${namespace} create secret generic ${oauthStateSecret} --from-literal=.bootstrap=1
  agentConfig = ''
    # velox-oauth-agent config. Never put secret values here; client_secret_env
    # names an env var injected from ${secretName}.
    #
    # Credential shapes and the login/rollout procedure:
    # docs/oauth-operator-runbook.md in the velox repo.

    [store]
    secret_name = "${oauthStateSecret}"
    namespace = "${namespace}"

    [server]
    # Pod probes reach this over the pod IP, so it cannot stay loopback; the
    # metrics surface carries no sensitive data (provider/state labels only).
    bind = "0.0.0.0:${toString agentPort}"

    [runtime]
    dir = "/oauth-runtime"

    [credentials.claude-primary]
    provider = "claude"
    client_id = "9d1c250a-e61b-44d9-88ed-5944d1962f5e"
    authorize_url = "https://claude.ai/oauth/authorize"
    token_url = "https://api.anthropic.com/v1/oauth/token"
    scopes = [
      "org:create_api_key",
      "user:profile",
      "user:inference",
      "user:sessions:claude_code",
      "user:mcp_servers"
    ]
    # Anthropic's registration does not allow dynamic loopback ports, so login
    # runs with --paste against this out-of-band callback page, which hands the
    # operator a "code#state" string the CLI splits and state-checks.
    redirect_uri = "https://platform.claude.com/oauth/code/callback"
    # code=true selects the out-of-band code display; prompt=login forces a
    # fresh authentication instead of silently reusing the browser session,
    # which would invalidate the previous refresh-token family on this
    # client_id.
    extra_authorize_params = { code = "true", prompt = "login" }

    [credentials.codex-primary]
    provider = "codex"
    client_id = "app_EMoamEEZ73f0CkXaXp7hrann"
    authorize_url = "https://auth.openai.com/oauth/authorize"
    token_url = "https://auth.openai.com/oauth/token"
    scopes = ["openid", "profile", "email", "offline_access"]
    workspace_id_claim = "https://api.openai.com/auth.chatgpt_account_id"
    # A TOML inline table has to be on one line with commas. Written across
    # several lines it does not parse, the agent refuses to start, and Velox
    # then fails its own startup on the access-token file the agent never wrote.
    extra_authorize_params = { id_token_add_organizations = "true", codex_cli_simplified_flow = "true", originator = "codex_cli_rs", prompt = "login" }

    [credentials.antigravity-primary]
    provider = "antigravity"
    client_id = "1071006060591-tmhssin2h21lcre235vtolojh4g403ep.apps.googleusercontent.com"
    client_secret_env = "ANTIGRAVITY_CLIENT_SECRET"
    authorize_url = "https://accounts.google.com/o/oauth2/v2/auth"
    token_url = "https://oauth2.googleapis.com/token"
    scopes = [
      "https://www.googleapis.com/auth/cloud-platform",
      "https://www.googleapis.com/auth/userinfo.email",
      "https://www.googleapis.com/auth/userinfo.profile",
      "https://www.googleapis.com/auth/cclog",
      "https://www.googleapis.com/auth/experimentsandconfigs"
    ]
    metadata_urls = [
      "https://daily-cloudcode-pa.googleapis.com/v1internal:loadCodeAssist",
      "https://cloudcode-pa.googleapis.com/v1internal:loadCodeAssist",
      "https://daily-cloudcode-pa.sandbox.googleapis.com/v1internal:loadCodeAssist",
    ]
    metadata_body_json = "{\"metadata\":{\"ideType\":\"ANTIGRAVITY\"}}"
    metadata_extract = "cloudaicompanionProject"

    [credentials.antigravity-secondary]
    provider = "antigravity"
    client_id = "1071006060591-tmhssin2h21lcre235vtolojh4g403ep.apps.googleusercontent.com"
    client_secret_env = "ANTIGRAVITY_CLIENT_SECRET"
    authorize_url = "https://accounts.google.com/o/oauth2/v2/auth"
    token_url = "https://oauth2.googleapis.com/token"
    scopes = [
      "https://www.googleapis.com/auth/cloud-platform",
      "https://www.googleapis.com/auth/userinfo.email",
      "https://www.googleapis.com/auth/userinfo.profile",
      "https://www.googleapis.com/auth/cclog",
      "https://www.googleapis.com/auth/experimentsandconfigs"
    ]
    metadata_urls = [
      "https://daily-cloudcode-pa.googleapis.com/v1internal:loadCodeAssist",
      "https://cloudcode-pa.googleapis.com/v1internal:loadCodeAssist",
      "https://daily-cloudcode-pa.sandbox.googleapis.com/v1internal:loadCodeAssist",
    ]
    metadata_body_json = "{\"metadata\":{\"ideType\":\"ANTIGRAVITY\"}}"
    metadata_extract = "cloudaicompanionProject"
  '';
  agentConfigHash = builtins.hashString "sha256" agentConfig;
in
{
  imports = lib.optional (!isOci) {
    kubernetes.resources = import ../_lib/oracle-service.nix {
      inherit kubenix homelab;
      name = app;
      loadBalancer = true;
      # Sable holds 8080 on the Oracle node.
      ports = [ { name = "http"; inherit port; targetPort = 8180; } ];
    };
  };

  kubernetes.resources.configMaps."${app}-config" = {
    metadata = {
      name = "${app}-config";
      inherit namespace;
    };
    data."velox.toml" = veloxConfig;
  };

  kubernetes.resources.configMaps."${agentApp}-config" = {
    metadata = {
      name = "${agentApp}-config";
      inherit namespace;
    };
    data."agent.toml" = agentConfig;
  };

  # Dedicated identity for the agent. The pod runs under this ServiceAccount
  # (the only identity the agent needs), with automountServiceAccountToken
  # disabled pod-wide and the token projected only into the agent container,
  # so the Velox container holds no Kubernetes credentials at all.
  kubernetes.resources.serviceAccounts.${agentApp} = {
    metadata = {
      name = agentApp;
      inherit namespace;
    };
  };

  # Least privilege: read and CAS-write exactly the one durable-state Secret.
  kubernetes.resources.roles.${agentApp} = {
    metadata = {
      name = agentApp;
      inherit namespace;
    };
    rules = [
      {
        apiGroups = [ "" ];
        resources = [ "secrets" ];
        resourceNames = [ oauthStateSecret ];
        verbs = [
          "get"
          "patch"
          "update"
        ];
      }
    ];
  };

  kubernetes.resources.roleBindings.${agentApp} = {
    metadata = {
      name = agentApp;
      inherit namespace;
    };
    subjects = [
      {
        kind = "ServiceAccount";
        name = agentApp;
        inherit namespace;
      }
    ];
    roleRef = {
      kind = "Role";
      name = agentApp;
      apiGroup = "rbac.authorization.k8s.io";
    };
  };

  submodules.instances.${app} = {
    submodule = "release";
    args = {
      # Never both at once: the OAuth refresh tokens rotate, so two agents would
      # invalidate each other.
      replicas = if isOci then 1 else 0;
      inherit namespace port secretName;
      image = {
        repository = "ghcr.io/josevictorferreira/velox";
        tag = imageTag;
        pullPolicy = "Always";
      };
      # Measured at ~2 MiB RSS serving traffic and ~10 MiB across 16 concurrent
      # streams; memory tracks connection count, not tokens streamed.
      resources = {
        requests = {
          cpu = "50m";
          memory = "64Mi";
        };
        limits = {
          cpu = "1000m";
          memory = "256Mi";
        };
      };
      values = {
        service.main = if isOci then { type = "ClusterIP"; } else { enabled = false; };

        defaultPodOptions.imagePullSecrets = [ { name = "ghcr-registry-secret"; } ];

        # Must exceed shutdown_drain_ms + shutdown_grace_ms (10s + 30s) or the
        # kubelet SIGKILLs mid-drain and severs in-flight streams.
        defaultPodOptions.terminationGracePeriodSeconds = 45;

        # The pod's identity exists solely for the agent; no token is
        # auto-mounted into any container. The agent gets one via an explicit
        # projected volume (see persistence.agent-sa-token below).
        defaultPodOptions.automountServiceAccountToken = false;

        # The chart's own ServiceAccount stays disabled; the pod runs under
        # the dedicated, least-privilege identity defined above.
        serviceAccount.main.enabled = false;
        controllers.main.serviceAccount.name = agentApp;

        controllers.main.pod.annotations."velox.josevictor.me/config-hash" = configHash;
        controllers.main.pod.annotations."velox.josevictor.me/oauth-agent-config-hash" = agentConfigHash;

        controllers.main.containers.main = {
          args = [
            "--config"
            "/etc/velox/velox.toml"
          ];
          probes = {
            # /healthz is pure liveness and never touches an upstream, so a
            # provider outage cannot restart the proxy. The kubelet's 1s default
            # timeout restarted a healthy pod whenever its node was CPU-starved,
            # and the restart is what clients saw as Envoy's 503 "connection
            # refused"; a minute of unresponsiveness is needed before a kill.
            liveness = {
              enabled = true;
              custom = true;
              spec = {
                httpGet = {
                  path = "/healthz";
                  inherit port;
                };
                initialDelaySeconds = 5;
                periodSeconds = 10;
                timeoutSeconds = 5;
                failureThreshold = 6;
              };
            };
            # /readyz reports not-ready while draining, which is what pulls this
            # pod out of the LoadBalancer before the listener closes.
            readiness = {
              enabled = true;
              custom = true;
              spec = {
                httpGet = {
                  path = "/readyz";
                  inherit port;
                };
                initialDelaySeconds = 2;
                periodSeconds = 5;
                timeoutSeconds = 3;
              };
            };
          };
        };

        # A native sidecar (init container with restartPolicy = "Always"), not a
        # plain container. The credential files live in an ephemeral emptyDir the
        # agent republishes on every pod start, and Velox fails startup on a
        # missing credential_file — as two ordinary containers they raced, so
        # Velox crash-looped on `credential_file ... does not exist` until the
        # agent caught up. Consumers saw that window as a Service with no ready
        # endpoints, which surfaces in clients as a rejected connection.
        controllers.main.initContainers.${agentApp} = {
          restartPolicy = "Always";
          image = {
            repository = "ghcr.io/josevictorferreira/${agentApp}";
            tag = imageTag;
            pullPolicy = "Always";
          };
          resources = {
            requests = {
              cpu = "50m";
              memory = "64Mi";
            };
            limits = {
              cpu = "500m";
              memory = "128Mi";
            };
          };
          securityContext = {
            runAsNonRoot = true;
            runAsUser = 65532;
            runAsGroup = 65532;
            readOnlyRootFilesystem = true;
            allowPrivilegeEscalation = false;
            capabilities.drop = [ "ALL" ];
          };
          probes = {
            # Liveness only. The agent's /readyz deliberately stays OUT of pod
            # readiness: an OAuth outage must never take the proxy out of
            # service (Velox falls back per combo instead).
            liveness = {
              enabled = true;
              custom = true;
              spec = {
                httpGet = {
                  path = "/healthz";
                  port = agentPort;
                };
                initialDelaySeconds = 5;
                periodSeconds = 15;
              };
            };
          };
          env.ANTIGRAVITY_CLIENT_SECRET.valueFrom.secretKeyRef = {
            name = secretName;
            key = "ANTIGRAVITY_CLIENT_SECRET";
          };
        };

        # Runs after the sidecar above (init containers start in key order) and
        # blocks `main` until every credential_file named in velox.toml exists.
        #
        # The wait is bounded and always exits 0 on purpose: the agent's /readyz
        # is deliberately kept out of pod readiness so an OAuth outage cannot
        # take the proxy out of service, and a gate that blocked forever would
        # reintroduce exactly that coupling. On timeout this degrades to the old
        # behaviour (Velox starts, fails, restarts) instead of wedging in Init.
        controllers.main.initContainers.wait-for-oauth-tokens = {
          image = {
            repository = "busybox";
            tag = "1.36.1";
          };
          command = [
            "sh"
            "-c"
          ];
          args = [
            ''
              for _ in $(seq 1 60); do
                if [ -f /etc/velox/oauth-runtime/claude-primary.access-token ] \
                  && [ -f /etc/velox/oauth-runtime/codex-primary.access-token ] \
                  && [ -f /etc/velox/oauth-runtime/antigravity-primary.access-token ] \
                  && [ -f /etc/velox/oauth-runtime/antigravity-secondary.access-token ]; then
                  echo "oauth credential files published"
                  exit 0
                fi
                sleep 1
              done
              echo "timed out waiting for oauth credential files; starting Velox anyway" >&2
              exit 0
            ''
          ];
          resources = {
            requests = {
              cpu = "50m";
              memory = "64Mi";
            };
            limits = {
              cpu = "100m";
              memory = "64Mi";
            };
          };
          securityContext = {
            runAsNonRoot = true;
            runAsUser = 65532;
            runAsGroup = 65532;
            readOnlyRootFilesystem = true;
            allowPrivilegeEscalation = false;
            capabilities.drop = [ "ALL" ];
          };
        };

        persistence.config = {
          enabled = true;
          type = "configMap";
          name = "${app}-config";
          advancedMounts.main.main = [
            {
              path = "/etc/velox/velox.toml";
              subPath = "velox.toml";
              readOnly = true;
            }
          ];
          items = [
            {
              key = "velox.toml";
              path = "velox.toml";
            }
          ];
        };

        # Shared token/metadata handoff: written 0600 + atomic rename by the
        # agent, read at dispatch time by Velox. Ephemeral by design — the
        # agent republishes from durable state after any pod restart.
        persistence."oauth-runtime" = {
          enabled = true;
          type = "emptyDir";
          advancedMounts.main = {
            main = [
              {
                path = "/etc/velox/oauth-runtime";
                readOnly = true;
              }
            ];
            ${agentApp} = [
              {
                path = "/oauth-runtime";
                readOnly = false;
              }
            ];
            wait-for-oauth-tokens = [
              {
                path = "/etc/velox/oauth-runtime";
                readOnly = true;
              }
            ];
          };
        };

        persistence."agent-config" = {
          enabled = true;
          type = "configMap";
          name = "${agentApp}-config";
          advancedMounts.main.${agentApp} = [
            {
              path = "/etc/velox-oauth/agent.toml";
              subPath = "agent.toml";
              readOnly = true;
            }
          ];
          items = [
            {
              key = "agent.toml";
              path = "agent.toml";
            }
          ];
        };

        # Replicates the standard service-account projection (token + CA),
        # mounted ONLY into the agent container.
        persistence."agent-sa-token" = {
          enabled = true;
          type = "custom";
          volumeSpec = {
            name = "agent-sa-token";
            projected = {
              defaultMode = 420;
              sources = [
                {
                  serviceAccountToken = {
                    path = "token";
                    expirationSeconds = 3607;
                  };
                }
                {
                  configMap = {
                    name = "kube-root-ca.crt";
                    items = [
                      {
                        key = "ca.crt";
                        path = "ca.crt";
                      }
                    ];
                  };
                }
              ];
            };
          };
          advancedMounts.main.${agentApp} = [
            {
              path = "/var/run/secrets/kubernetes.io/serviceaccount";
              readOnly = true;
            }
          ];
        };
      };
    };
  };
}
