{ lib, homelab, ... }:

# Hindsight's own embedding and reranking models, served by llama.cpp. On this
# ARM node the 8-bit GGUFs rerank about 4x faster than the PyTorch and ONNX
# runtimes built into Hindsight, in about a third of the memory.
#
# The GGUFs live in /var/lib/oci-volumes/hindsight-models and are not published
# anywhere. To rebuild one from huggingface.co/hindsight-ai/<model>:
#   convert_hf_to_gguf.py <model> --outtype q8_0 --outfile <model>-q8_0.gguf
# hs-rerank-1 first needs "classifier_activation": "gelu" in its config.json
# (the converter does not know the name gelu_pytorch_tanh).
let
  name = "hindsight-models";
  namespace = homelab.kubernetes.namespaces.applications;
  labels.app = name;
  hostVolume = import ../_host-volume.nix {
    inherit lib homelab;
    claim = name;
    size = "1Gi";
  };

  servers = {
    embed = {
      port = 8081;
      model = "hs-embed-1";
      args = [ "--embedding" "--pooling" "mean" ];
    };
    rerank = {
      port = 8082;
      model = "hs-rerank-1";
      args = [ "--rerank" ];
    };
  };

  mkContainer = containerName: server: {
    name = containerName;
    image = "ghcr.io/ggml-org/llama.cpp:server-b13849@sha256:70418097fb0c345b461a32359a2ac0273e7bf455180037ee4ebc0952dbe220c2";
    command = [
      "/app/llama-server"
      "--model"
      "/models/${server.model}-q8_0.gguf"
      "--alias"
      server.model
      "--host"
      "0.0.0.0"
      "--port"
      (toString server.port)
      "--threads"
      "2"
      # Four slots of 8192 tokens, the models' limit. One input must fit in a
      # single micro-batch, so that is 8192 too.
      "--parallel"
      "4"
      "--ctx-size"
      "32768"
      "--batch-size"
      "8192"
      "--ubatch-size"
      "8192"
      "--no-webui"
    ] ++ server.args;
    ports = [ { name = containerName; containerPort = server.port; } ];
    readinessProbe = {
      httpGet = { path = "/health"; port = server.port; };
      periodSeconds = 10;
    };
    livenessProbe = {
      httpGet = { path = "/health"; port = server.port; };
      initialDelaySeconds = 30;
      periodSeconds = 30;
      timeoutSeconds = 10;
    };
    resources = {
      requests = { cpu = "100m"; memory = "384Mi"; };
      limits = { cpu = "2"; memory = "1Gi"; };
    };
    securityContext = {
      allowPrivilegeEscalation = false;
      readOnlyRootFilesystem = true;
      capabilities.drop = [ "ALL" ];
    };
    volumeMounts = [ { name = "models"; mountPath = "/models"; readOnly = true; } ];
  };
in
{
  kubernetes.resources = lib.mkMerge [
    hostVolume
    {
      persistentVolumeClaims.${name} = {
        metadata = { inherit name namespace; };
        spec = {
          accessModes = [ "ReadWriteOnce" ];
          resources.requests.storage = "1Gi";
        };
      };

      deployments.${name} = {
        metadata = { inherit name namespace; };
        spec = {
          replicas = 1;
          selector.matchLabels = labels;
          template = {
            metadata = { inherit labels; };
            spec = {
              securityContext = {
                runAsNonRoot = true;
                runAsUser = 65534;
                runAsGroup = 65534;
              };
              containers = lib.mapAttrsToList mkContainer servers;
              volumes = [ { name = "models"; persistentVolumeClaim.claimName = name; } ];
            };
          };
        };
      };

      services.${name} = {
        metadata = { inherit name namespace; };
        spec = {
          selector = labels;
          ports = lib.mapAttrsToList (portName: server: {
            name = portName;
            inherit (server) port;
            targetPort = server.port;
          }) servers;
        };
      };
    }
  ];
}
