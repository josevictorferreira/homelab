{ kubenix, homelab, ... }:

# The subset of home's apps/postgresql-auth.enc.nix that the Oracle apps use
# (tuwunel-media-retention reads admin-password).
{
  kubernetes.resources.secrets."postgresql-auth" = {
    type = "Opaque";
    metadata.namespace = homelab.kubernetes.namespaces.applications;
    stringData."admin-password" = kubenix.lib.secretsFor "postgresql_admin_password";
  };
}
