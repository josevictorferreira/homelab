{ lib, kubenix, homelab, ... }:

let
  namespace = homelab.kubernetes.namespaces.applications;
  secretName = "hindsight-secrets";
  # Runs on the Oracle cluster since 2026-12-29 (.agents/features/0007-hermes-oci).
  # Home keeps it at 0 for rollback and forwards the Service to the Oracle node.
  isOci = homelab ? kubernetesHome;
  replicas = if isOci then 1 else 0;
  # The Oracle cluster has no priority classes.
  priorityClassName = if isOci then null else "preemptible";
  toOracle =
    name: port:
    import ../_lib/oracle-service.nix {
      inherit kubenix homelab name;
      ports = [ { name = "http"; inherit port; targetPort = port; } ];
    };
  # On the Oracle cluster the home cluster reaches these over Tailscale, so
  # they are published on the node there.
  mainService = if isOci then { type = "LoadBalancer"; } else { enabled = false; };
  # Oracle runs both models itself (kubenix-oci/apps/hindsight-models.nix). Home keeps
  # the hosted ones, which its rollback copy of the database was embedded with.
  models =
    if isOci then
      {
        embeddings = "hs-embed-1";
        embeddingsUrl = "http://hindsight-models.${namespace}.svc.cluster.local:8081/v1";
        reranker = "hs-rerank-1";
        rerankerUrl = "http://hindsight-models.${namespace}.svc.cluster.local:8082/v1";
      }
    else
      {
        embeddings = "intfloat/multilingual-e5-large";
        embeddingsUrl = "https://openrouter.ai/api/v1";
        reranker = "Qwen/Qwen3-Reranker-0.6B";
        rerankerUrl = "https://api.siliconflow.com/v1";
      };
  # Multi-arch index digests: home is amd64, the Oracle node aarch64.
  apiImage = {
    repository = "ghcr.io/vectorize-io/hindsight-api";
    tag = "1.4.1@sha256:1725126377c91ae634eb2cdac6056f9344402780e89bbbc1b05b9df11b2b70fc";
    pullPolicy = "IfNotPresent";
  };
  apiImageRef = "${apiImage.repository}:${apiImage.tag}";
in
{
  imports = lib.optionals (!isOci) [
    { kubernetes.resources = toOracle "hindsight-api" 8888; }
    { kubernetes.resources = toOracle "hindsight-cp" 3000; }
  ];

  submodules.instances = {
    hindsight-api = {
      submodule = "release";
      args = {
        inherit namespace;
        inherit replicas;
        image = apiImage;
        port = 8888;
        secretName = secretName;
        resources = {
          requests = {
            cpu = "50m";
            memory = "512Mi";
          };
          limits = {
            cpu = "1000m";
            memory = "2Gi";
          };
        };
        inherit priorityClassName;
        values = {
          service.main = mainService;
          controllers.main.containers.main = {
            env = {
              HINDSIGHT_API_VECTOR_EXTENSION = "pgvector";
              HINDSIGHT_API_TEXT_SEARCH_EXTENSION = "native";
              HINDSIGHT_API_TEXT_SEARCH_EXTENSION_NATIVE_LANGUAGE = "portuguese";
              HINDSIGHT_API_PORT = "8888";
              HINDSIGHT_API_HOST = "0.0.0.0";
              HINDSIGHT_API_LLM_PROVIDER = "openai";
              HINDSIGHT_API_LLM_MODEL = "pippin";
              HINDSIGHT_API_LLM_BASE_URL = "http://${kubenix.lib.serviceHostFor "velox" namespace}:8080/v1";
              HINDSIGHT_API_REFLECT_LLM_MODEL = "glm-5-3-flash-zai";
              HINDSIGHT_API_MENTAL_MODEL_REFRESH_LLM_MODEL = "glm-5-3-flash-zai";
              # "typesafe" is the System One wire format, which Velox serves on /v1/systemone.
              HINDSIGHT_API_DECISION_MODEL_PROVIDER = "typesafe";
              HINDSIGHT_API_DECISION_MODEL_MODEL = "pplx-decider-flash";
              HINDSIGHT_API_DECISION_MODEL_BASE_URL = "http://${kubenix.lib.serviceHostFor "velox" namespace}:8080";
              # The decision model also ranks recall (better and faster than the reranker on
              # our memories). It runs on a rate-limited free tier, so when it fails the
              # reranker below takes over. The default timeout of 60 s would delay that.
              HINDSIGHT_API_RECALL_DECISION_MODEL_FALLBACK = "true";
              HINDSIGHT_API_DECISION_MODEL_TIMEOUT = "5";
              # Changing the embedding model needs `hindsight-admin reembed` first: the stored
              # vectors only match the model that wrote them.
              HINDSIGHT_API_EMBEDDINGS_PROVIDER = "openai";
              HINDSIGHT_API_EMBEDDINGS_OPENAI_BASE_URL = models.embeddingsUrl;
              HINDSIGHT_API_EMBEDDINGS_OPENAI_MODEL = models.embeddings;
              # "siliconflow" is the Cohere-style /rerank client, which llama.cpp also serves.
              HINDSIGHT_API_RERANKER_PROVIDER = "siliconflow";
              HINDSIGHT_API_RERANKER_SILICONFLOW_MODEL = models.reranker;
              HINDSIGHT_API_RERANKER_SILICONFLOW_TIMEOUT = "60";
              HINDSIGHT_API_RERANKER_SILICONFLOW_BASE_URL = models.rerankerUrl;
              # Hermes waits 3 s for the first recall of a session; 100 candidates take
              # 3-5 s on the Oracle node's CPU. 32 was starving recall quality.
              HINDSIGHT_API_RERANKER_MAX_CANDIDATES = "50";
              # Fail-open tail: if the reranker is down, recall degrades to RRF fusion
              # order instead of erroring (server seeds final scores from RRF rank).
              HINDSIGHT_API_RERANKER_1_PROVIDER = "rrf";
              # Default missions for banks that do not set their own (copied from the
              # homelab bank); a bank's own config still wins.
              HINDSIGHT_API_RETAIN_MISSION = "Always extract technical decisions, API design choices, architectural trade-offs, blockers, and error messages. Ignore greetings, small talk, and scheduling logistics.";
              HINDSIGHT_API_REFLECT_MISSION = "You are the reflection engine for this memory bank. Answer by prioritizing explicit decisions and verified facts over loose notes or early drafts; when temporal conflicts arise, treat the most recent, well-grounded evidence as current without erasing historical context. Clearly separate: (1) direct answer, (2) active decisions/constraints, and (3) gaps or uncertainties. If the bank lacks sufficient evidence for a decision, explicitly state that there is no record rather than inferring.";
              HINDSIGHT_API_OBSERVATIONS_MISSION = "Identify evolving preferences, recurring patterns, behavioral shifts, and contradictions\nwith prior knowledge. Focus on durable patterns — not transient states. Highlight when\nuser behavior contradicts previous observations.";
              HINDSIGHT_API_WORKER_MAX_SLOTS = "8";
              HINDSIGHT_API_WORKER_CONSOLIDATION_RESERVED_SLOTS = "2";
              # Prune the async_operations audit trail after 90 days (default 0 = never;
              # had grown to 11.7k rows over 6 months).
              HINDSIGHT_API_OPERATION_RETENTION_DAYS = "90";
              HINDSIGHT_API_LLM_TIMEOUT = "120";
              HINDSIGHT_API_LLM_MAX_RETRIES = "2";
              # pippin leans on rate-limited free models, so retain and consolidation get one
              # call each; the third global permit keeps reflect (Z.AI) from waiting on them.
              HINDSIGHT_API_LLM_MAX_CONCURRENT = "3";
              HINDSIGHT_API_RETAIN_LLM_MAX_CONCURRENT = "1";
              HINDSIGHT_API_CONSOLIDATION_LLM_MAX_CONCURRENT = "1";
              HINDSIGHT_API_RETAIN_LLM_TIMEOUT = "300";
              HINDSIGHT_API_RETAIN_LLM_MAX_RETRIES = "2";
              HINDSIGHT_API_CONSOLIDATION_LLM_TIMEOUT = "300";
              HINDSIGHT_API_CONSOLIDATION_LLM_MAX_RETRIES = "2";
            };
            probes = {
              liveness = {
                enabled = true;
                custom = true;
                spec = {
                  httpGet = {
                    path = "/health";
                    port = 8888;
                  };
                  initialDelaySeconds = 30;
                  periodSeconds = 10;
                  timeoutSeconds = 5;
                  failureThreshold = 3;
                };
              };
              readiness = {
                enabled = true;
                custom = true;
                spec = {
                  httpGet = {
                    path = "/health";
                    port = 8888;
                  };
                  initialDelaySeconds = 10;
                  periodSeconds = 5;
                  timeoutSeconds = 3;
                  failureThreshold = 3;
                };
              };
              startup = {
                enabled = true;
                custom = true;
                spec = {
                  httpGet = {
                    path = "/health";
                    port = 8888;
                  };
                  initialDelaySeconds = 10;
                  periodSeconds = 10;
                  timeoutSeconds = 5;
                  failureThreshold = 60;
                };
              };
            };
          };
        };
      };
    };

    hindsight-cp = {
      submodule = "release";
      args = {
        inherit namespace;
        inherit replicas;
        image = {
          repository = "ghcr.io/vectorize-io/hindsight-control-plane";
          tag = "1.4.1@sha256:2916acd0ef1c4a66c5f90e7ea76427a004970a68c74f5f6cf1806b36141f3d06";
          pullPolicy = "IfNotPresent";
        };
        port = 3000;
        secretName = secretName;
        resources = {
          requests = {
            cpu = "250m";
            memory = "512Mi";
          };
          limits = {
            cpu = "1000m";
            memory = "2Gi";
          };
        };
        inherit priorityClassName;
        values = {
          service.main = mainService;
          controllers.main.containers.main = {
            env = {
              HINDSIGHT_CP_DATAPLANE_API_URL = "http://hindsight-api:8888";
              NODE_ENV = "production";
              HINDSIGHT_CP_HOSTNAME = "0.0.0.0";
              HINDSIGHT_CP_PORT = "3000";
            };
            probes = {
              liveness = {
                enabled = true;
                custom = true;
                spec = {
                  tcpSocket = {
                    port = 3000;
                  };
                  initialDelaySeconds = 30;
                  periodSeconds = 10;
                  timeoutSeconds = 5;
                  failureThreshold = 3;
                };
              };
              readiness = {
                enabled = true;
                custom = true;
                spec = {
                  tcpSocket = {
                    port = 3000;
                  };
                  initialDelaySeconds = 10;
                  periodSeconds = 5;
                  timeoutSeconds = 3;
                  failureThreshold = 3;
                };
              };
            };
          };
          ingress.main = {
            enabled = true;
            className = kubenix.lib.defaultIngressClass;
            annotations = { };
            hosts = [
              {
                host = kubenix.lib.domainFor "hindsight";
                paths = [
                  {
                    path = "/";
                    service.name = "hindsight-cp";
                    service.port = 3000;
                  }
                ];
              }
            ];
            tls = [
              {
                secretName = kubenix.lib.defaultTLSSecret;
                hosts = [ (kubenix.lib.domainFor "hindsight") ];
              }
            ];
          };
        };
      };
    };
  };

  # Reaper: reset async_operations stuck in "processing" because their
  # hindsight-api worker pod no longer exists. The poller serialises
  # consolidation per bank, so a dead worker can permanently block a bank.
  kubernetes.resources.serviceAccounts."hindsight-reaper" = {
    metadata = {
      name = "hindsight-reaper";
      inherit namespace;
    };
  };

  kubernetes.resources.roles."hindsight-reaper" = {
    metadata = {
      name = "hindsight-reaper";
      inherit namespace;
    };
    rules = [
      {
        apiGroups = [ "" ];
        resources = [ "pods" ];
        verbs = [
          "get"
          "list"
        ];
      }
    ];
  };

  kubernetes.resources.roleBindings."hindsight-reaper" = {
    metadata = {
      name = "hindsight-reaper";
      inherit namespace;
    };
    subjects = [
      {
        kind = "ServiceAccount";
        name = "hindsight-reaper";
        inherit namespace;
      }
    ];
    roleRef = {
      kind = "Role";
      name = "hindsight-reaper";
      apiGroup = "rbac.authorization.k8s.io";
    };
  };

  kubernetes.resources.cronJobs."hindsight-reaper" = {
    metadata = {
      name = "hindsight-reaper";
      inherit namespace;
    };
    spec = {
      suspend = !isOci;
      schedule = "*/10 * * * *";
      concurrencyPolicy = "Forbid";
      jobTemplate.spec.template.spec = {
        serviceAccountName = "hindsight-reaper";
        restartPolicy = "OnFailure";
        containers = [
          {
            name = "hindsight-reaper";
            image = apiImageRef;
            imagePullPolicy = "IfNotPresent";
            envFrom = [ { secretRef.name = "hindsight-secrets"; } ];
            env = [
              {
                name = "HINDSIGHT_REAPER_STALE_MINUTES";
                value = "5";
              }
            ];
            command = [
              "python3"
              "-c"
              ''
                import json
                import os
                import ssl
                import sys
                import urllib.request
                from datetime import datetime, timedelta, timezone

                import sqlalchemy as sa
                from sqlalchemy import text

                TOKEN_PATH = '/var/run/secrets/kubernetes.io/serviceaccount/token'
                CA_PATH = '/var/run/secrets/kubernetes.io/serviceaccount/ca.crt'
                NAMESPACE_PATH = '/var/run/secrets/kubernetes.io/serviceaccount/namespace'

                STALE_MINUTES = int(os.environ.get('HINDSIGHT_REAPER_STALE_MINUTES', '5'))
                DB_URL = os.environ['HINDSIGHT_API_DATABASE_URL']


                def live_hindsight_api_pods():
                    host = os.environ['KUBERNETES_SERVICE_HOST']
                    port = os.environ['KUBERNETES_SERVICE_PORT']
                    namespace = open(NAMESPACE_PATH).read().strip()
                    token = open(TOKEN_PATH).read().strip()
                    url = (
                        f'https://{host}:{port}/api/v1/namespaces/{namespace}/pods'
                        '?labelSelector=app.kubernetes.io%2Fname%3Dhindsight-api'
                    )
                    req = urllib.request.Request(url, headers={'Authorization': f'Bearer {token}'})
                    ctx = ssl.create_default_context(cafile=CA_PATH)
                    with urllib.request.urlopen(req, context=ctx, timeout=30) as resp:
                        data = json.loads(resp.read().decode())
                    return {item['metadata']['name'] for item in data.get('items', [])}


                def main():
                    live = live_hindsight_api_pods()
                    print(f'live hindsight-api pods: {sorted(live)}')

                    if not live:
                        print('no live hindsight-api pods; skipping reset')
                        return

                    engine = sa.create_engine(DB_URL)
                    with engine.begin() as conn:
                        result = conn.execute(
                            text("""
                                SELECT operation_id, bank_id, operation_type, worker_id, updated_at
                                FROM async_operations
                                WHERE status = 'processing'
                                  AND worker_id LIKE 'hindsight-api-%'
                                  AND worker_id NOT IN :live
                                  AND updated_at < now() - interval '1 minute' * :stale
                                ORDER BY updated_at
                            """),
                            {
                                'live': tuple(live),
                                'stale': STALE_MINUTES,
                            },
                        )
                        rows = result.mappings().fetchall()

                        if not rows:
                            print('no stale processing operations found')
                            return

                        print(f'resetting {len(rows)} stale operation(s):')
                        for row in rows:
                            print(
                                f"  {row['operation_id']} {row['bank_id']}"
                                f" {row['operation_type']} {row['worker_id']}"
                                f" {row['updated_at']}"
                            )

                        ids = [row['operation_id'] for row in rows]
                        update = conn.execute(
                            text("""
                                UPDATE async_operations
                                SET status = 'pending',
                                    worker_id = NULL,
                                    claimed_at = NULL,
                                    retry_count = 0,
                                    next_retry_at = NULL,
                                    updated_at = now()
                                WHERE operation_id = ANY(:ids)
                                  AND status = 'processing'
                            """),
                            {'ids': ids},
                        )
                        print(f'reset {update.rowcount} operation(s) to pending')


                if __name__ == '__main__':
                    try:
                        main()
                    except Exception as e:
                        print(f'error: {e}', file=sys.stderr)
                        sys.exit(1)
              ''
            ];
            resources = {
              requests = {
                # apps namespace LimitRange enforces min 50m CPU/container;
                # 10m was silently rejected (FailedCreate), so the reaper never ran.
                cpu = "50m";
                memory = "64Mi";
              };
              limits = {
                cpu = "100m";
                memory = "128Mi";
              };
            };
          }
        ];
      };
    };
  };
}
