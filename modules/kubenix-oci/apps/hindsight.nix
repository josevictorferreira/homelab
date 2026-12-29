{ lib, ... }:

# Home module, rendered with the Oracle cluster settings. At 0 until the
# cutover, when the hindsight database is restored into the Oracle Postgres.
{
  imports = [ ../../kubenix/apps/hindsight.nix ];

  submodules.instances = {
    hindsight-api.args.replicas = 0;
    hindsight-cp.args.replicas = 0;
  };

  kubernetes.resources.cronJobs."hindsight-reaper".spec.suspend = lib.mkForce true;
}
