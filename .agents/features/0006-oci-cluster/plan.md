# 0006 — Separate k3s cluster on lab-oci-bk (Matrix + Blocky)

**Goal:** Matrix (tuwunel, mautrix-discord/slack/whatsapp, Sable) and a second Blocky keep working when the home
machines are off at night. They run on a second, independent single-node k3s cluster on `lab-oci-bk`
(Oracle A1, aarch64, 4 OCPU / 24 GB / 195 GB disk, tailnet-only at 100.104.138.109), managed the same way as home:
NixOS + kubenix → `.k8s-oci/` → its own Flux.

**Not in scope:** joining the home cluster, public (non-Tailscale) access, moving anything else.

## Facts this plan rests on (checked 2026-12-19)

- Every image has an arm64 build: tuwunel v1.9.4, mautrix discord v0.7.7 / slack + whatsapp v0.2610.0, blocky v0.36.0,
  sable-next, postgres 18. Sable's current pin is the amd64 child digest (`sable.nix:7`) → re-pin to the index digest.
- `matrix.josevictor.me`, `josevictor.me`, `sable.josevictor.me` have **no public DNS**; they resolve only via Blocky
  (→ home ingress 10.10.10.110). Clients therefore already depend on LAN or Tailscale + Blocky.
- Home pods **can** reach 100.104.138.109 (tested from the hermes pod), so in-cluster callers can be kept unchanged.
- tuwunel data: 13 GB used on a 30 Gi RBD. Bridge DBs: `mautrix_*_v2` ≈ 410 MB. OCI has 41 GB free (MinIO mirror 139 GB).
- Bridge appservice registrations are stored in tuwunel's DB (registered via admin room), so they move with its data.
- `lab-oci-bk` runs NixOS 25.05; home runs 26.05 with k3s pinned to `k3s_1_36`.
- Giving `lab-oci-bk` the existing `k8s-control-plane` role today would **join the home cluster** (4th etcd member via the
  VIP, keepalived would claim 10.10.10.250 locally). The new cluster must use its own profile.

## Design

| Concern | Choice | Why |
|---|---|---|
| k3s profile | New `modules/profiles/k8s-standalone.nix`: single server, `--cluster-init`, own token `k3s_token_oci`, `--node-ip`/`--tls-san` = tailnet IP, API on 6443, no haproxy/keepalived/VIP | Keeps the home profiles untouched; impossible to join the home cluster by accident |
| CNI / LB / ingress / storage | Stock k3s: flannel, servicelb, traefik, local-path | One node, no L2 network to announce on; Cilium/Rook add nothing here |
| Manifests | `modules/kubenix-oci/` → `.k8s-oci/`, `make manifests-oci`, `manifests-oci.lock`; `default.nix` takes a `root` + cluster config; `_lib` defaults overridable (`defaultStorageClass = "local-path"`, `defaultIngressClass = "traefik"`) | Same pipeline, same SOPS key, second tree |
| Cluster config | `config/kubernetes-oci.nix`; the OCI renderer passes `homelab // { kubernetes = oci; }` so app modules keep reading `homelab.kubernetes.*` | App files can be moved nearly as-is |
| GitOps | Second Flux: `.k8s-oci/flux-system/gotk-{components,sync}.yaml`, Kustomization `path: ./.k8s-oci`, reusing the `flux-system` deploy key and `sops-age` secrets | Same workflow: commit → Flux |
| Postgres | Plain `postgres:18` StatefulSet (one instance, local-path), daily `pg_dump` CronJob to the box's MinIO | ~410 MB of bridge data; an operator is not worth it here |
| TLS | cert-manager + existing `cloudflare-issuer` (DNS-01) issuing `wildcard-tls` on OCI | Same domain and token |
| Client access | Both Blockys map `matrix.`, `sable.` and `josevictor.me` → 100.104.138.109; traefik listens on the node's ports 80/443 | Works on LAN and on Tailscale, day and night |
| Home callers (hermes, sftpgo relay, homelab-bridge, openclaw) | Home cluster keeps a Service `tuwunel` (apps ns, port 8008) with a manual EndpointSlice → 100.104.138.109:8008 | Zero config changes in those apps |
| Discord media retention CronJob | Moves to OCI with tuwunel and the discord bridge DB | Needs both |
| Rollback | Home tuwunel/bridges scaled to 0 but PVCs kept untouched until the user signs off | Switch back = revert commits + scale up |

## Phases (each ends with a check; nothing proceeds on a failed check)

0. **Prereqs** — upgrade `lab-oci-bk` NixOS 25.05 → 26.05 (copy+switch, see memory `deploy-rs-broken-use-copy-switch`);
   cap the MinIO offsite mirror so ≥ 25 GB stays free; add SOPS key `k3s_token_oci` (**needs user consent**).
   *Check:* `nixos-version` 26.05, `df /` ≥ 25 GB free, key present.
1. **Pipeline** — generalize `kubenix/default.nix`, `commands.nix` (`mkManifests`), `flake.nix` (`gen-manifests-oci`),
   `.sops.yaml` rule for `^\.k8s-oci/`, `.gitleaks.toml`. *Check:* `make manifests` output for home is byte-identical
   (no diff in `.k8s/`), `make manifests-oci` produces an encrypted `.k8s-oci/`.
2. **Cluster** — `k8s-standalone` profile + role on `lab-oci-bk`, firewall unchanged (tailscale0 trusted), k3s on;
   `make kubesync-oci` writes a `ze-oci` kube context. *Check:* `kubectl --context ze-oci get nodes` Ready, Flux Ready,
   home cluster unaffected (`etcdctl member list` still beta/delta only).
3. **Platform on OCI** — namespaces, cert-manager + `wildcard-tls`, Postgres, Blocky (no Redis; config generated for
   OCI). *Check:* certificate Ready; `dig @100.104.138.109 matrix.josevictor.me` answers.
4. **Matrix stack, cold** — tuwunel, bridges, Sable, retention job on OCI with replicas 0. *Check:* manifests apply cleanly.
5. **Cutover (planned downtime ~30 min)** — scale home tuwunel + bridges to 0; dump/restore `mautrix_*_v2` into OCI
   Postgres; copy tuwunel's RocksDB (13 GB) RBD → OCI local-path; scale OCI up; switch home Blocky mappings and add the
   home `tuwunel` EndpointSlice Service. *Check:* `/_matrix/client/versions` via `https://matrix.josevictor.me` from LAN
   and from a Tailscale phone; send a message in each bridged room type; hermes and sftpgo relay post successfully.
6. **Night test** — after one real night with home off: Matrix + bridges kept working. Then user decides when to delete
   the home PVCs (`tuwunel-data-v2`, `mautrix-*`) and the home DBs.

## Open questions for the user

1. Consent to add the SOPS key `k3s_token_oci` (CLAUDE.md rule 4).
2. OK with stock k3s (traefik/servicelb/local-path) instead of Cilium on OCI?
3. Planned downtime window for phase 5.
4. Should the MinIO offsite mirror on OCI be capped/trimmed to make room (it is the only thing competing for disk)?

## Status (2026-12-20)

- Phases 0–5 done. Cutover 10:49 → 11:02 (-03): commits 6501e5f3 (home stop + reader),
  d6398b31 (reader 64Mi LimitRange minimum), 6b254561 (Oracle live + reroute).
- Verified: tuwunel volume byte-identical (13.27 GB), bridge volumes identical with ownership
  restored, bridge DBs restored (only vchord's own table missing — extension not on the Oracle
  image, bridges don't use it); both Blockys send matrix./sable. to the Oracle node; HTTPS via
  traefik; home pods reach tuwunel through the selectorless Service; Discord bridge reconnected.
- Rollback copy: home PVCs `tuwunel-data-v2`, `mautrix-*` and DBs `mautrix_*_v2` untouched.

### Done after the cutover

- `.well-known` via home ingress: Cilium marks ingress Envoy traffic 0x80000 (identity 8), which is
  Tailscale's bypass fwmark, so it skipped table 52. Fixed with a main-table route
  (`oci-tailnet-route` service, k8s-server profile; c3cb5820, a253c8c2).
- tuwunel-media-retention runs on Oracle with a native `backup-toolbox:1.0.0-arm64` (52d09c11);
  the home copy stays suspended.
- Daily 04:30 restic backup of the Oracle cluster to the Always Free bucket
  `homelab-oci-cluster-backup` (terranix): tuwunel managed RocksDB backup (triggered via the admin
  room), media, bridge volumes, `pg_dumpall` (5e4f2483). Restore: restic restore, then
  `tuwunel --restore-backup`.

### Open

1. Tailscale admin console: add 100.104.138.109 as a second nameserver (needs the user), or
   tailnet DNS stops at night with home.
2. Phase 6: one real night with home off, then the user decides when to delete the home copies.
3. The 20 GB Always Free object-storage cap: first snapshot ~13 GB; watch growth.
