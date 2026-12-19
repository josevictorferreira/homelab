{ kubenix, homelab, ... }:

{
  kubernetes.resources.secrets."postgresql-superuser" = {
    metadata.namespace = homelab.kubernetes.namespaces.databases;
    type = "Opaque";
    stringData = {
      username = "postgres";
      password = kubenix.lib.secretsFor "postgresql_admin_password";
    };
  };
}
