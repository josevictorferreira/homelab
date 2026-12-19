{ lib, pkgs, kubenix, homelab, ... }:

let
  isModuleFile = name:
    lib.hasSuffix ".nix" name
    && name != "default.nix"
    && !(lib.hasPrefix "_" name);

  discover = dir: rel:
    let
      entries = builtins.readDir dir;
      items = lib.mapAttrsToList (name: type: { inherit name type; }) entries;

      files = lib.filter (e: e.type == "regular" && isModuleFile e.name) items;
      dirs = lib.filter (e: e.type == "directory") items;

      here = map
        (e: {
          # Path arithmetic (not string interpolation) keeps the file inside the
          # flake source, so relative imports between module trees resolve.
          path = dir + "/${e.name}";
          rel = if rel == "" then e.name else "${rel}/${e.name}";
        })
        files;

      below = lib.concatMap
        (e:
          discover
            (dir + "/${e.name}")
            (if rel == "" then e.name else "${rel}/${e.name}")
        )
        dirs;
    in
    here ++ below;

  hasIgnoredSegment = rel:
    let segs = lib.splitString "/" rel;
    in builtins.any (seg: lib.hasPrefix "_" seg) segs;

  modulesIn = root:
    lib.filter (m: !(hasIgnoredSegment m.rel)) (discover root "");

  # One renderer per cluster. Every cluster shares ./_base.nix and ./_lib; only
  # the source folder and the `homelab.kubernetes` settings differ.
  mkClusterRenderer = { root, clusterHomelab, drvName }:
    let
      kubenixModule = kubenix // {
        lib = (import (kubenix + "/lib/default.nix") {
          inherit lib pkgs;
        }) // (import ./_lib { inherit pkgs; homelab = clusterHomelab; });
      };

      evalModule = system: filePath:
        (kubenixModule.evalModules.${system} {
          modules = [
            ./_base.nix
            filePath
          ];
          specialArgs = {
            kubenix = kubenixModule;
            homelab = clusterHomelab;
          };
        }).config.kubernetes.resultYAML;
    in
    system: pkgs:
    let
      copyCmds = lib.concatStringsSep "\n" (map
        (m:
          let
            dest = "${lib.removeSuffix ".nix" m.rel}.yaml";
          in
          ''
            install -D -m 0755 ${evalModule system m.path} "$out/${dest}"
            chmod 0644 "$out/${dest}"
            echo "Copied ${m.rel} to $out/${dest}"
          ''
        )
        (modulesIn root));
    in
    pkgs.runCommand drvName { } ''
      set -euo pipefail
      mkdir -p "$out"
      ${copyCmds}
    '';
in
{
  # Home cluster: modules/kubenix -> .k8s
  mkRenderer = mkClusterRenderer {
    root = ./.;
    clusterHomelab = homelab;
    drvName = "gen-k8s-manifests";
  };

  # Oracle cluster on lab-oci-bk: modules/kubenix-oci -> .k8s-oci
  mkRendererOci = mkClusterRenderer {
    root = ../kubenix-oci;
    # kubernetesHome keeps the home settings reachable (shared Blocky config).
    clusterHomelab = homelab // {
      kubernetes = homelab.kubernetesOci;
      kubernetesHome = homelab.kubernetes;
    };
    drvName = "gen-k8s-manifests-oci";
  };
}
