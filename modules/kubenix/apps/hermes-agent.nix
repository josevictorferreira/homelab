{ lib, kubenix, homelab, ... }:

let
  name = "hermes-agent";
  namespace = homelab.kubernetes.namespaces.applications;
  # Runs on the Oracle cluster since 2026-12-29 (.agents/features/0007-hermes-oci).
  # Home keeps it at 0 for rollback and forwards the Service to the Oracle node.
  isOci = homelab ? kubernetesHome;
  # Multi-arch index digest: home is amd64, the Oracle node aarch64.
  image = "docker.io/nousresearch/hermes-agent:v1.1.3@sha256:321d1f195d57d4662b7a3677216017ee38ca0fd461e5a01ac2ccb5cac0545527";
  kubectlArch = if isOci then "arm64" else "amd64";
  envFromSecret = [
    { secretRef.name = "${name}-env"; }
  ];
  dataVolumeMounts = [
    {
      name = "hermes-data";
      mountPath = "/opt/data";
      subPath = "hermes";
    }
    {
      name = "hermes-data";
      mountPath = "/shared/notetaking";
      subPath = "notetaking";
    }
    {
      name = "hermes-data";
      mountPath = "/shared/mel-dynamica";
      subPath = "mel-dynamica";
    }
    {
      name = "hermes-data";
      mountPath = "/shared/personal-finances";
      subPath = "personal-finances";
    }
    {
      name = "hermes-data";
      mountPath = "/shared/images";
      subPath = "images";
    }
    {
      name = "hermes-data";
      mountPath = "/shared/3d-models";
      subPath = "3d-models";
    }
    {
      name = "hermes-data";
      mountPath = "/shared/books";
      subPath = "books";
    }
    {
      name = "hermes-data";
      mountPath = "/opt/hermes/scripts/whatsapp-bridge/node_modules";
      subPath = "whatsapp-bridge-node_modules";
    }
  ];
  dataVolumes = [
    {
      name = "hermes-data";
      persistentVolumeClaim.claimName = kubenix.lib.sharedStorage.rootPVC;
    }
  ];
  # Installed software and caches nobody else needs to see: plugin venvs
  # (~21k files each), the uv cache and pip --user packages. On the shared
  # CephFS they were ~1.2M of its ~1.8M entries, so they live on a pod-local
  # RBD volume mounted over the same paths instead.
  localPVC = "${name}-local";
  localVolumeMounts = [
    {
      name = "hermes-local";
      mountPath = "/opt/data/installs";
      subPath = "installs";
    }
    {
      name = "hermes-local";
      mountPath = "/opt/data/cache";
      subPath = "cache";
    }
    {
      name = "hermes-local";
      mountPath = "/opt/data/.local";
      subPath = "local";
    }
    # Target of the per-profile cache symlinks (see seedLocalVolumeInitContainer).
    {
      name = "hermes-local";
      mountPath = "/opt/local/profiles";
      subPath = "profiles";
    }
  ];
  localVolumes = [
    {
      name = "hermes-local";
      persistentVolumeClaim.claimName = localPVC;
    }
  ];
  sshKeyVolumeMounts = [
    {
      name = "sandbox-nix-ssh";
      mountPath = "/etc/hermes/sandbox-nix-ssh";
      readOnly = true;
    }
  ];
  sshKeyVolumes = [
    {
      name = "sandbox-nix-ssh";
      secret = {
        secretName = "${name}-sandbox-nix-ssh";
        defaultMode = 288;
      };
    }
  ];
  commonSecurityContext = {
    allowPrivilegeEscalation = false;
    runAsNonRoot = true;
    runAsUser = 10000;
    runAsGroup = 2002;
    capabilities.drop = [ "ALL" ];
  };
  # Profile dirs under /opt/data are setgid + group-owned by users (GID 100) and
  # private to "other" (o---). The gateway runs as uid
  # 10000 (not the dir owner), so it must join GID 100 to traverse profile
  # dirs and read each profile's config.yaml.
  # fsGroup must be 100 (users) to match the shared CephFS volume root, which is
  # uid 10000 / gid 100. With OnRootMismatch, a differing fsGroup (e.g. 2002)
  # makes kubelet recursively chown every inode on the whole shared volume on
  # each mount; that exceeds kubelet's 2min mount timeout, retries forever and
  # saturates the MDS. 100 also keeps the 0440 ssh-key secret readable, since
  # the process joins GID 100 below.
  podSecurityContext = {
    fsGroup = 100;
    fsGroupChangePolicy = "OnRootMismatch";
    supplementalGroups = [ 100 ];
  };
  cliWrapper = {
    name = "${name}-cli-wrapper";
    mountPath = "/usr/local/bin/hermes";
    volumeName = "cli-wrapper";
  };

  # Common env vars shared across all gateway containers.
  commonEnv = [
    {
      name = "HERMES_UID";
      value = "10000";
    }
    {
      name = "HERMES_GID";
      value = "2002";
    }
    # The startup watchdog (default 300s) kills the gateway when a startup phase
    # outlives its window. On CephFS the per-profile state.db auto-maintenance
    # (prune + VACUUM rewrite of multi-100MB DBs) is I/O-bound with near-zero
    # CPU, so the CPU-fallback extension (3x300s) is not enough and the gateway
    # crash-loops mid-VACUUM, rolling back the WAL every time — it can never
    # finish. 2h lets a one-time VACUUM complete; afterwards the 24h prune
    # throttle + 30-day VACUUM throttle + freelist-ratio gate keep startups fast.
    {
      name = "HERMES_STARTUP_WATCHDOG_TIMEOUT_S";
      value = "7200";
    }
    {
      name = "TZ";
      value = homelab.timeZone;
    }
    # Shared config via Managed Scope: /opt/data/managed/config.yaml is overlaid
    # (leaf-level, managed wins) on top of every profile's config.yaml, so all
    # profiles share one config. Any key in it is pinned for every profile, so
    # per-profile keys (model.default, agent.reasoning_effort, agent.max_turns,
    # tts.velox.voice, skills.disabled) must stay out of it; the default
    # profile's own values live in /opt/data/config.yaml.
    {
      name = "HERMES_MANAGED_DIR";
      value = "/opt/data/managed";
    }
    # The image defaults HERMES_WRITE_SAFE_ROOT=/opt/data, which blocks agent
    # writes to the sibling /shared/* mounts ("protected system/credential file").
    # Empty disables the single-prefix restriction entirely (the code returns None
    # for an empty value); "/" does NOT work because it checks startswith("/"+"/")
    # == "//" and denies everything. The independent credential denylist
    # (ssh/.env/.aws/.kube/etc.) still protects secrets regardless.
    {
      name = "HERMES_WRITE_SAFE_ROOT";
      value = "";
    }
    {
      name = "AGENT_BROWSER_ENGINE";
      value = "chrome";
    }
    {
      name = "CAMOFOX_URL";
      value = "http://camofox.${namespace}.svc.cluster.local:9377";
    }
    {
      name = "HINDSIGHT_MODE";
      value = "local_external";
    }
    {
      name = "HINDSIGHT_API_URL";
      value = "http://hindsight-api.${namespace}.svc.cluster.local:8888";
    }
    {
      name = "HINDSIGHT_BANK_ID";
      value = "hermes";
    }
    {
      name = "HINDSIGHT_BUDGET";
      value = "mid";
    }
    {
      name = "HINDSIGHT_API_KEY";
      value = "dummy";
    }
    {
      name = "HINDSIGHT_LLM_API_KEY";
      value = "dummy";
    }
    {
      name = "GITHUB_TOKEN";
      valueFrom.secretKeyRef = {
        name = "${name}-env";
        key = "GITHUB_TOKEN";
      };
    }
    {
      name = "GH_TOKEN";
      valueFrom.secretKeyRef = {
        name = "${name}-env";
        key = "GH_TOKEN";
      };
    }
    # Pin git commit identity. GIT_AUTHOR_*/GIT_COMMITTER_* env take precedence
    # over any per-workspace `git config user.email`, so agents can't improvise
    # author emails (which previously leaked attribution to unrelated GitHub
    # accounts that happened to own those emails, e.g. hermes@nousresearch.com).
    # Uses the owner's GitHub no-reply address so commits attribute correctly.
    {
      name = "GIT_AUTHOR_NAME";
      value = "José Victor Ferreira";
    }
    {
      name = "GIT_AUTHOR_EMAIL";
      value = "4625612+josevictorferreira@users.noreply.github.com";
    }
    {
      name = "GIT_COMMITTER_NAME";
      value = "José Victor Ferreira";
    }
    {
      name = "GIT_COMMITTER_EMAIL";
      value = "4625612+josevictorferreira@users.noreply.github.com";
    }
    {
      name = "PATH";
      value = "/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:/opt/hermes/.venv/bin:/opt/data/.local/bin";
    }
    {
      name = "PYTHONPATH";
      # Match the image venv minor (3.14 since v0.21.6). Native user-site
      # modules are ABI-locked to this minor; bump it on every image Python bump.
      value = "/opt/data/.local/lib/python3.14/site-packages";
    }
    {
      name = "PYTHONUSERBASE";
      value = "/opt/data/.local";
    }
    {
      name = "PIP_USER";
      value = "true";
    }
    {
      name = "PIP_REQUIRE_VIRTUALENV";
      value = "false";
    }
    # Routes the `ssh` terminal backend at the sandbox-nix worker.  Host/user/key
    # are env-only in hermes (no terminal.ssh_* config keys exist), so they must
    # live here rather than in config.yaml.  Which profiles actually use them is
    # decided per-profile by terminal.backend: only valygar is set to `ssh`;
    # every other profile stays `local` and ignores these.
    {
      name = "TERMINAL_SSH_HOST";
      value = "sandbox-nix.apps.svc.cluster.local";
    }
    {
      name = "TERMINAL_SSH_USER";
      value = "hermes-agent";
    }
    {
      name = "TERMINAL_SSH_KEY";
      value = "/etc/hermes/sandbox-nix-ssh/ssh-private-key";
    }
  ];

  # Single multiplexed gateway container.  gateway.multiplex_profiles is enabled
  # in the default profile's config.yaml so this one process serves messages
  # for every profile (mel, luna, etc.) using each profile's own credentials.
  multiplexGatewayContainer =
    let
      bootstrap = ''
                        # Group-writable by default so any hermes process (and the
                        # host user, all in GID 100) can always overwrite shared files.
                        umask 0002
                        # Bootstrap pip if not present
                        command -v pip >/dev/null 2>&1 || command -v pip3 >/dev/null 2>&1 || {
                          python3 -c "import urllib.request; exec(urllib.request.urlopen('https://bootstrap.pypa.io/get-pip.py').read())" --user -q 2>/dev/null || true
                        }
                        # Bootstrap faster-whisper for audio transcription
                        python3 -c "import faster_whisper" 2>/dev/null || {
                          pip install --user -q faster-whisper 2>/dev/null || true
                        }
                        # Bootstrap Matrix dependencies at the versions the platform pins.
                        # The image bumps these pins on upgrade; the user-site copies on the
                        # PVC persist the old versions, so install the exact pins when they drift.
                        python3 -c "import importlib.metadata as m, sys; sys.exit(0 if m.version('mautrix') == '0.21.2' and m.version('aiohttp') == '3.14.5' else 1)" 2>/dev/null || {
                          python3 -m pip install --user --break-system-packages 'mautrix[encryption]==0.21.2' aiohttp==3.14.5 asyncpg aiosqlite Markdown aiohttp-socks 2>/dev/null || true
                        }
                        # Bootstrap hindsight-client at the version the catalog memory
                        # plugin requires (floor 0.10.1 since hindsight plugin 1.x; the
                        # provider left core for the catalog). The plugin bumps this pin on
                        # update; the user-site copy on the PVC persists the old version,
                        # so install the exact pin when they drift.
                        python3 -c "import importlib.metadata as m, sys; sys.exit(0 if m.version('hindsight-client') == '0.10.3' else 1)" 2>/dev/null || {
                          python3 -m pip install --user --break-system-packages 'hindsight-client==0.10.3' 2>/dev/null || true
                        }
                        # Bootstrap kubectl if not present
                        command -v kubectl >/dev/null 2>&1 || {
                          python3 -c "
        import urllib.request, os, stat, shutil
        url = 'https://dl.k8s.io/release/v1.32.6/bin/linux/${kubectlArch}/kubectl'
        tmp = '/tmp/kubectl'
        dest = '/opt/data/.local/bin/kubectl'
        os.makedirs('/opt/data/.local/bin', exist_ok=True)
        urllib.request.urlretrieve(url, tmp)
        os.chmod(tmp, stat.S_IRWXU | stat.S_IRGRP | stat.S_IXGRP | stat.S_IROTH | stat.S_IXOTH)
        shutil.move(tmp, dest)
                " 2>/dev/null || true
                        }
                        # Bootstrap WhatsApp bridge dependencies if needed
                        if [ "''${WHATSAPP_ENABLED:-false}" = "true" ]; then
                          if [ -d /opt/hermes/scripts/whatsapp-bridge ] && [ ! -f /opt/hermes/scripts/whatsapp-bridge/node_modules/@whiskeysockets/baileys/package.json ]; then
                            mkdir -p /opt/data/whatsapp-bridge-node_modules
                            if [ ! -f /opt/data/whatsapp-bridge-node_modules/@whiskeysockets/baileys/package.json ]; then
                              (cd /opt/hermes/scripts/whatsapp-bridge && cp -r node_modules /opt/data/whatsapp-bridge-node_modules 2>/dev/null) || true
                              (cd /opt/hermes/scripts/whatsapp-bridge && NODE_OPTIONS="--max-old-space-size=256" npm install --production --no-audit --maxsockets 1 --prefer-offline 2>/dev/null) || true
                              (cd /opt/hermes/scripts/whatsapp-bridge && cp -r node_modules /opt/data/whatsapp-bridge-node_modules 2>/dev/null) || true
                            fi
                            rm -rf /opt/hermes/scripts/whatsapp-bridge/node_modules
                            ln -s /opt/data/whatsapp-bridge-node_modules /opt/hermes/scripts/whatsapp-bridge/node_modules
                          fi
                        fi
                          # Fix Baileys 7.x syncFullHistory for incoming messages
                          sed -i 's/syncFullHistory: false/syncFullHistory: true/' /opt/hermes/scripts/whatsapp-bridge/bridge.js 2>/dev/null || true
      '';
    in
    {
      name = "gateway-multiplex";
      inherit image;
      imagePullPolicy = "IfNotPresent";
      command = [
        "/bin/sh"
        "-c"
        ''
          ${bootstrap}
          exec hermes gateway run
        ''
      ];
      env = commonEnv ++ [
        {
          name = "HOME";
          value = "/opt/data";
        }
        {
          name = "HERMES_HOME";
          value = "/opt/data";
        }
      ];
      envFrom = envFromSecret;
      volumeMounts =
        dataVolumeMounts
        ++ localVolumeMounts
        ++ sshKeyVolumeMounts
        ++ [
          {
            name = cliWrapper.volumeName;
            mountPath = cliWrapper.mountPath;
            subPath = "hermes";
          }
        ];
      ports = [
        # The gateway's Webapp (`webapp:` in config.yaml), served by `gateway run` itself. Replaces the deprecated `hermes dashboard` backend; the Ingress for
        # hermes.josevictor.me terminates TLS in front of it.
        {
          name = "webapp";
          containerPort = 9120;
          protocol = "TCP";
        }
      ];
      # Every kanban worker (an agent process) runs inside this container next to the
      # gateway. At 500m the cgroup throttled ~30% of periods with two workers, the event
      # loop stalled >10s and workers lost their session turn lease (worker_receipt_timeout).
      resources = {
        requests = {
          cpu = "500m";
          memory = "1Gi";
        };
        limits = {
          cpu = "1500m";
          memory = "2Gi";
        };
      };
      securityContext = commonSecurityContext;
    };

  # SQLite WAL is not crash-safe on CephFS (state.db and kanban.db kept corrupting), so the
  # config sets database.journal_mode: delete. Hermes never downgrades an existing WAL file on
  # open, so convert every store here, before the gateway opens them. It refuses (and leaves the
  # file alone) while any other process holds a store; already-converted files are a no-op.
  # The hermes-lcm plugin forces WAL on its own lcm.db, so that file is left out.
  journalModeInitContainer = {
    name = "sqlite-journal-mode";
    inherit image;
    imagePullPolicy = "IfNotPresent";
    command = [
      "/bin/sh"
      "-c"
      ''
        umask 0002
        for db in /opt/data/*.db /opt/data/profiles/*/*.db /opt/data/profiles/*/cron/*.db /opt/data/cron/*.db /opt/data/kanban/boards/*/kanban.db; do
          [ -f "$db" ] || continue
          case "$db" in */lcm.db) continue ;; esac
          # Header bytes 18-19 are "2 2" only for WAL. Each hermes CLI cold start costs
          # ~40s on CephFS, so only invoke it for files that still need converting.
          [ "$(od -An -tu1 -j18 -N2 "$db" 2>/dev/null | tr -s ' ')" = " 2 2" ] || continue
          /opt/hermes/.venv/bin/hermes sessions set-journal-mode delete --db "$db" || true
        done
      ''
    ];
    env = commonEnv ++ [
      {
        name = "HOME";
        value = "/opt/data";
      }
      {
        name = "HERMES_HOME";
        value = "/opt/data";
      }
    ];
    volumeMounts = dataVolumeMounts ++ localVolumeMounts;
    resources = {
      requests = {
        cpu = "100m";
        memory = "256Mi";
      };
      limits = {
        cpu = "500m";
        memory = "512Mi";
      };
    };
    securityContext = commonSecurityContext;
  };

  # Creates the local volume's subPath dirs (kubelet would create missing ones
  # root-owned, unwritable for uid 10000) and, once, seeds the volume from the
  # old CephFS copies: .local and each install minus its stale venvs, keeping
  # only the venv facts.json points at. The cache is left to refill. Venvs carry
  # absolute paths, which still match because the mount paths are unchanged.
  #
  # Per-profile caches live under each profile's HERMES_HOME, whose paths hermes
  # does not let us configure, and profiles come and go at runtime. So on every
  # start each profile's cache dirs become symlinks into the local volume. An
  # existing CephFS dir is renamed into .local-volume-trash (one MDS op) rather
  # than copied or deleted, since a recursive delete on CephFS takes hours.
  seedLocalVolumeInitContainer = {
    name = "seed-local-volume";
    inherit image;
    imagePullPolicy = "IfNotPresent";
    command = [
      "python3"
      "-c"
      ''
        import json, os, shutil, time

        src, dst = "/mnt/cephfs-hermes", "/mnt/local"
        os.umask(0o002)
        for sub in ("installs", "cache", "local"):
            os.makedirs(os.path.join(dst, sub), exist_ok=True)

        def copy(a, b, ignore=None):
            shutil.copytree(a, b, symlinks=True, ignore=ignore, dirs_exist_ok=True)

        marker = os.path.join(dst, ".seeded")
        if not os.path.exists(marker):
            if os.path.isdir(os.path.join(src, ".local")):
                copy(os.path.join(src, ".local"), os.path.join(dst, "local"))

            installs = os.path.join(src, "installs")
            for install in os.listdir(installs) if os.path.isdir(installs) else []:
                a, b = os.path.join(installs, install), os.path.join(dst, "installs", install)
                copy(a, b, ignore=lambda d, names: ["environments"] if d == a else [])
                try:
                    with open(os.path.join(a, "facts.json")) as f:
                        packages = json.load(f)["packages"].values()
                except (OSError, ValueError, KeyError):
                    continue
                for pkg in packages:
                    env = pkg["environment"].split("/environments/")[1].split("/")[0]
                    copy(os.path.join(a, "environments", env), os.path.join(b, "environments", env))

            open(marker, "w").close()

        # (name, home relative to /opt/data, cache dirs). The root is the default
        # profile; its cache/ is already a volume mount.
        cache_dirs = [".cache", ".npm", "lsp", "cache", "home/.cache"]
        profiles = os.path.join(src, "profiles")
        homes = [("_root", ".", [".cache", ".npm"])] + [
            (p, os.path.join("profiles", p), cache_dirs)
            for p in sorted(os.listdir(profiles))
            if os.path.isdir(os.path.join(profiles, p))
        ]
        trash = os.path.join(src, ".local-volume-trash")
        for name, home, dirs in homes:
            for d in dirs:
                link = os.path.join(src, home, d)
                rel = os.path.join(name, d)
                try:
                    os.makedirs(os.path.join(dst, "profiles", rel), exist_ok=True)
                    if os.path.islink(link):
                        continue
                    if not os.path.isdir(os.path.dirname(link)):
                        continue
                    if os.path.exists(link):
                        # cache/ also holds inbound attachments sessions may still
                        # reference; it is small, so keep its contents.
                        if d == "cache":
                            copy(link, os.path.join(dst, "profiles", rel))
                        os.makedirs(trash, exist_ok=True)
                        os.rename(link, os.path.join(trash, "%s-%d" % (rel.replace("/", "__"), time.time_ns())))
                    os.symlink(os.path.join("/opt/local/profiles", rel), link)
                except OSError as e:
                    print("cache symlink %s: %s" % (link, e), flush=True)
      ''
    ];
    volumeMounts = [
      {
        name = "hermes-data";
        mountPath = "/mnt/cephfs-hermes";
        subPath = "hermes";
      }
      {
        name = "hermes-local";
        mountPath = "/mnt/local";
      }
    ];
    resources = {
      requests = {
        cpu = "100m";
        memory = "256Mi";
      };
      limits = {
        cpu = "500m";
        memory = "512Mi";
      };
    };
    securityContext = commonSecurityContext;
  };

  containers = [
    multiplexGatewayContainer
  ];

  gatewayPorts = [
    {
      name = "webhook";
      port = 8644;
      targetPort = 8644;
    }
    {
      name = "webapp";
      port = 9120;
      targetPort = 9120;
    }
  ];

in
{
  imports = lib.optional (!isOci) {
    kubernetes.resources = import ../_lib/oracle-service.nix {
      inherit kubenix homelab;
      name = "${name}-gateway";
      ports = gatewayPorts;
    };
  };

  kubernetes.resources.configMaps."${cliWrapper.name}" = {
    metadata.namespace = namespace;
    data.hermes = ''
      #!/bin/sh
      if [ "$(id -u)" = "0" ]; then
        exec gosu 10000:2002 /opt/hermes/.venv/bin/hermes "$@"
      fi
      exec /opt/hermes/.venv/bin/hermes "$@"
    '';
  };

  kubernetes.resources.persistentVolumeClaims."${localPVC}" = {
    metadata = { inherit namespace; };
    spec = {
      accessModes = [ "ReadWriteOnce" ];
      storageClassName = kubenix.lib.defaultStorageClass;
      resources.requests.storage = "20Gi";
    };
  };

  # Run directly as the hermes runtime user. With per-profile HERMES_HOME on
  # CephFS, root without DAC capabilities cannot traverse the 0700 profile dirs.
  kubernetes.resources.deployments."${name}-gateway" = {
    metadata = {
      name = "${name}-gateway";
      inherit namespace;
      labels = {
        app = name;
        component = "gateway";
      };
    };
    spec = {
      # Never both at once: two gateways would both answer on Matrix.
      replicas = if isOci then 1 else 0;
      strategy.type = "Recreate";
      selector.matchLabels = {
        app = name;
        component = "gateway";
      };
      template = {
        metadata.labels = {
          app = name;
          component = "gateway";
        };
        spec = {
          securityContext = podSecurityContext;
          # The pause container becomes PID 1 and reaps orphaned children. The image's
          # /usr/bin/tini is now an s6-overlay shim that cannot start as non-root.
          shareProcessNamespace = true;
          terminationGracePeriodSeconds = 60;
          imagePullSecrets = [ { name = "ghcr-registry-secret"; } ];
          initContainers = [
            seedLocalVolumeInitContainer
            journalModeInitContainer
          ];
          inherit containers;
          volumes =
            dataVolumes
            ++ localVolumes
            ++ sshKeyVolumes
            ++ [
              {
                name = cliWrapper.volumeName;
                configMap = {
                  name = cliWrapper.name;
                  defaultMode = 493;
                };
              }
            ];
        };
      };
    };
  };

  # Webhook platform (hermes `platforms.webhook`, port 8644) and the Webapp (port 9120),
  # both on the multiplex gateway. The webhook port is reached from the homelab-bridge
  # Funnel sidecar at /hermes/*; the Webapp serves hermes.josevictor.me through the Ingress.
  kubernetes.resources.services."${name}-gateway" = lib.mkIf isOci {
    metadata = {
      name = "${name}-gateway";
      inherit namespace;
      labels.app = name;
    };
    spec = {
      type = "LoadBalancer";
      selector = {
        app = name;
        component = "gateway";
      };
      ports = gatewayPorts;
    };
  };

  # hermes.josevictor.me -> the gateway's Webapp. The Ingress keeps its historical
  # `-dashboard` name so Flux updates the backend in place instead of deleting and
  # recreating the Ingress (which would briefly unclaim the host).
  kubernetes.resources.ingresses."${name}-dashboard" = {
    metadata = {
      name = "${name}-dashboard";
      inherit namespace;
      annotations = { };
    };
    spec = {
      ingressClassName = kubenix.lib.defaultIngressClass;
      tls = [
        {
          hosts = [ (kubenix.lib.domainFor "hermes") ];
          secretName = kubenix.lib.defaultTLSSecret;
        }
      ];
      rules = [
        {
          host = kubenix.lib.domainFor "hermes";
          http.paths = [
            {
              path = "/";
              pathType = "Prefix";
              backend.service = {
                name = "${name}-gateway";
                port.number = 9120;
              };
            }
          ];
        }
      ];
    };
  };

  kubernetes.resources.clusterRoles."${name}-readonly" = {
    metadata.labels.app = name;
    rules = [
      {
        apiGroups = [ "" ];
        resources = [
          "pods"
          "pods/log"
          "pods/status"
          "nodes"
          "services"
          "endpoints"
          "configmaps"
          "events"
          "namespaces"
          "persistentvolumes"
          "persistentvolumeclaims"
        ];
        verbs = [
          "get"
          "list"
          "watch"
          "delete"
        ];
      }
      {
        apiGroups = [ "apps" ];
        resources = [
          "deployments"
          "statefulsets"
          "daemonsets"
          "replicasets"
        ];
        verbs = [
          "get"
          "list"
          "watch"
        ];
      }
    ];
  };

  kubernetes.resources.clusterRoleBindings."${name}-readonly" = {
    metadata.labels.app = name;
    roleRef = {
      apiGroup = "rbac.authorization.k8s.io";
      kind = "ClusterRole";
      name = "${name}-readonly";
    };
    subjects = [
      {
        kind = "ServiceAccount";
        name = "default";
        namespace = namespace;
      }
    ];
  };
}
