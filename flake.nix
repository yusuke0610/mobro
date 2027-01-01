{
  description = "mobro — issue 1 件を PR にする";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
  };

  outputs =
    { self, nixpkgs }:
    let
      # x86_64-darwin は nixpkgs が 26.11 で対応をやめたので入れない。
      systems = [
        "aarch64-darwin"
        "aarch64-linux"
        "x86_64-linux"
      ];
      forAllSystems = f: nixpkgs.lib.genAttrs systems (system: f nixpkgs.legacyPackages.${system});
    in
    {
      # ホストに Docker を入れなくて済むよう、クライアントも VM もここで揃える（ADR 0004）。
      devShells = forAllSystems (pkgs: {
        default = pkgs.mkShell {
          name = "mobro";
          packages = with pkgs; [
            colima
            docker-client
            docker-buildx
            go_1_26
            # Mac では、この環境の中だと Apple の git が動かないことがある（ADR 0009）。
            gitMinimal
            # 検査に使う。
            jq
            shellcheck
          ];

          shellHook = ''
            # mobro とだけ打てるようにする。
            export PATH="$(git rev-parse --show-toplevel 2>/dev/null || pwd)/bin:$PATH"
            # 専用の VM に向ける。ほかのプロジェクトの docker の向き先は変えない。
            export MOBRO_COLIMA_PROFILE=mobro
            export COLIMA_HOME="$HOME/.colima"
            export DOCKER_HOST="unix://$COLIMA_HOME/$MOBRO_COLIMA_PROFILE/docker.sock"
            # ~/.docker は Docker Desktop の認証やプラグインを指していることがあり、
            # 人によって結果が変わるので使わない。
            export DOCKER_CONFIG="''${XDG_CACHE_HOME:-$HOME/.cache}/mobro/docker"
          '';
        };
      });

      formatter = forAllSystems (pkgs: pkgs.nixfmt);
    };
}
