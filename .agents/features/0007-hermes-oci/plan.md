# Hermes, Velox and Hindsight on the Oracle cluster

Goal: the agents, their LLM gateway and their memory keep working while home is off.
Decided 2026-12-29: shared folders are two-way synced, sandbox-nix stays home, the user approves the cutover.

## Design

- All Hermes profiles move. The ssh-backend profiles (irenicus, jaheira, keldorn, valygar) reach
  sandbox-nix at home through `kubenix-oci/apps/home-services.nix`; they pause when home is off.
- Velox: arm64 images are tagged `:arm64`. In-cluster port 8080, tailnet port 8180 (Sable holds 8080).
- Hindsight: `pgvector/pgvector:0.8.6-pg18-bookworm` replaces plain Postgres 18 on Oracle (same Debian).
  vchord and its one index (`idx_mental_models_embedding_vchordrq`) are left behind.
- Data: `/var/lib/oci-volumes/cephfs-shared-storage-root`. `images/` (163 GB) stays home.
- Not copied: amd64 installs, venvs and tools, caches, `hermes/workspace` (lives with the sandbox).

## Before the cutover

- [x] arm64 images, manifests at 0 replicas
- [x] Hindsight dump + restore tested in a scratch container (2026-12-29, about 2 min dump + 1 min restore, counts match).
      Dump from Oracle's postgresql-0 with `pg_dump -h 10.10.10.101 -Fc`, not through home's kubectl exec (stream was cut).
      Restore with `PGOPTIONS="-c max_parallel_maintenance_workers=0 -c maintenance_work_mem=384MB"` and a `-L` list
      without vchord: parallel HNSW builds overflow the pod's 64 MB /dev/shm.
- [x] Hindsight 1.4.1 tried on Oracle (arm64) against restored data, through home's Velox (2026-12-29): healthy, recall
      returns nearly the same memories as home in 2-3 s. About 420 MB of memory; its image takes 4.2 GB of disk.
- [x] Hermes data pre-copied 2026-12-29, the five shared folders match home (rsync from the node's CephFS mount, not kubectl exec: streams get cut)
- [x] Syncthing for notetaking, personal-finances, mel-dynamica, books, 3d-models: live since 2026-12-29, about 10 s
      each way. Home dials out to Oracle:22000. Replaced and deleted files stay 30 days in the pod's `/state/versions`.
      Three root-only (0700) folders under 3d-models are skipped; Hermes cannot read them at home either.
      The final rsync must leave these five folders alone.
- [x] camofox and loki through the `home-tunnel` pod (ssh into sandbox-nix). Not on the LAN: subnet routers SNAT, so
      a source rule could not single out the Oracle node.
      Camofox runs on Oracle itself since 2027-01-01; home keeps its own for Valoris.
- [x] Read-only home kubeconfig for the kubectl cron jobs (mel, ted): account `hermes-agent-remote`, SOPS `hermes_home_kube_token`
- [x] Image pins: digests in home modules were amd64-only; Oracle pins the index. After the cutover use the index for
      both, and pin index digests on every upgrade.
- [x] `mel/scripts/valoris_failed_jobs_daily.py`: `postgresql-rw` must become 10.10.10.101
- [x] Camera scripts (`/shared/images`): only `cctv-cleanup` is scheduled (mel and ted, weekly, older than 14 days).
      At the cutover replace both jobs with a CronJob at home. Its pattern is `2026-*`, so it stops matching in 2027.
- [x] Velox's LAN providers at 10.10.10.10 (:8099, :11434): reachable, but both refuse connections from home too (not running)
- [x] Backup: Hermes data in restic since 2026-12-29; the free bucket is 20 GB in total

## Cutover (done 2026-12-29, 21:58 to 22:09)

1. Home: Hermes, Velox, Hindsight to 0. Two Hermes gateways or two OAuth agents must never run together.
2. Swap the Oracle Postgres image (restarts the Matrix bridges' database), restore `hindsight`.
3. Copy the `velox-oauth-state` Secret; final rsync with `--delete`.
4. Oracle replicas to 1: Velox, Hindsight, then Hermes. Unsuspend the reaper.
5. Home Services become selectorless and point at 100.104.138.109, as was done for tuwunel.
6. Check a Matrix reply per profile, memory recall, a sandbox command, and Valoris/Domus/Glyph through Velox.

What came up, and is fixed:
- Oracle has no PriorityClass `preemptible`; Hindsight's pods were refused until the class was dropped there.
- Above 85% disk the kubelet deletes images that no pod uses yet, so pre-pulled images can vanish before the start.
- Hermes installs were rebuilt for arm64: pip packages at home's versions, `gh` in `/opt/data/bin`, profile shortcuts.
- `protonmail-bridge` (Mel) was missing on Oracle; it now goes through `home-tunnel`.

Expected while home is off: Valoris log triage (Loki), Mel's mail and Readeck jobs, and the sandbox fail.
LAN clients cannot use 10.10.10.158:8080 any more (same as tuwunel's address); use https://velox.josevictor.me.

Open:
- [x] Disk: eviction limit lowered from 10% to 5% (about 10 GB) on 2026-12-30.
- [ ] Velox `.#deploy` now builds on the Oracle node, but has not been run end to end: a Rust build needs disk first.
- [ ] Claude login in velox-oauth-agent is `invalid_grant` since before the move (seen 2026-12-23): log in again.

Rollback: Oracle to 0, copy `velox-oauth-state` back (refresh tokens rotate), revert, home to 1.
