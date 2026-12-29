{ homelab, ... }:

# Read-only access to this cluster for the Hermes gateway on the Oracle cluster
# (kubectl cron jobs). The control plane fills the token into the Secret; it is
# copied by hand to the SOPS key `hermes_home_kube_token`.
let
  name = "hermes-agent-remote";
  namespace = homelab.kubernetes.namespaces.applications;
  verbs = [ "get" "list" "watch" ];
in
{
  kubernetes.resources = {
    serviceAccounts.${name}.metadata = { inherit name namespace; };

    secrets."${name}-token" = {
      metadata = {
        name = "${name}-token";
        inherit namespace;
        annotations."kubernetes.io/service-account.name" = name;
      };
      type = "kubernetes.io/service-account-token";
    };

    clusterRoles.${name}.rules = [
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
        inherit verbs;
      }
      {
        apiGroups = [ "apps" ];
        resources = [ "deployments" "statefulsets" "daemonsets" "replicasets" ];
        inherit verbs;
      }
    ];

    clusterRoleBindings.${name} = {
      roleRef = {
        apiGroup = "rbac.authorization.k8s.io";
        kind = "ClusterRole";
        inherit name;
      };
      subjects = [{ kind = "ServiceAccount"; inherit name namespace; }];
    };
  };
}
