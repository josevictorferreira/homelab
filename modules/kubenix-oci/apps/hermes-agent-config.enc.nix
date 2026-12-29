{ kubenix, homelab, ... }:

# Same module as home, plus a kubeconfig for the home cluster: the kubectl cron
# jobs are about home, not about the cluster the gateway runs in.
let
  # Public certificate of the home cluster's API server CA.
  homeClusterCa = "LS0tLS1CRUdJTiBDRVJUSUZJQ0FURS0tLS0tCk1JSUJkekNDQVIyZ0F3SUJBZ0lCQURBS0JnZ3Foa2pPUFFRREFqQWpNU0V3SHdZRFZRUUREQmhyTTNNdGMyVnkKZG1WeUxXTmhRREUzTlRVek9ETTVNREl3SGhjTk1qVXdPREUyTWpJek9ESXlXaGNOTXpVd09ERTBNakl6T0RJeQpXakFqTVNFd0h3WURWUVFEREJock0zTXRjMlZ5ZG1WeUxXTmhRREUzTlRVek9ETTVNREl3V1RBVEJnY3Foa2pPClBRSUJCZ2dxaGtqT1BRTUJCd05DQUFRdzFpVE5WS2R6blRMZE0zS1lsMW5wRG0rN1pvOVFobCtoRXM4TThSWVMKV0pxaSsrdDZRRjFUK2xWZDRDNTRVYXdqVnJLUFpnK0c3ZDJJRzhEejB0Rk9vMEl3UURBT0JnTlZIUThCQWY4RQpCQU1DQXFRd0R3WURWUjBUQVFIL0JBVXdBd0VCL3pBZEJnTlZIUTRFRmdRVXNubmxMUVdkeU05bU5wTVpNRmVrCkJvZ0FNTU13Q2dZSUtvWkl6ajBFQXdJRFNBQXdSUUlnVllsR1dTdE1oekZRbEtLbHhmSmdMYnpSQVlkR1Y4QzUKdUZDVExZOE91bVFDSVFDUFpIbU01OUZTcUdGaEU5RTlUdzFLdnRaYWE2TDJSSTN6djB1UE1scFhmQT09Ci0tLS0tRU5EIENFUlRJRklDQVRFLS0tLS0K";
in
{
  imports = [ ../../kubenix/apps/hermes-agent-config.enc.nix ];

  kubernetes.resources.secrets.hermes-agent-home-kubeconfig = {
    metadata.namespace = homelab.kubernetes.namespaces.applications;
    stringData.config = ''
      apiVersion: v1
      kind: Config
      current-context: home
      clusters:
        - name: home
          cluster:
            server: https://${homelab.kubernetesHome.vipAddress}:6443
            certificate-authority-data: ${homeClusterCa}
      users:
        - name: hermes
          user:
            token: ${kubenix.lib.secretsInlineFor "hermes_home_kube_token"}
      contexts:
        - name: home
          context:
            cluster: home
            user: hermes
            namespace: ${homelab.kubernetesHome.namespaces.applications}
    '';
  };
}
