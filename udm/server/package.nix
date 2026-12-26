{ buildGoModule, lib }:
buildGoModule {
  pname = "udm-server";
  version = "1";
  src = lib.fileset.toSource {
    root = ./.;
    fileset = lib.fileset.unions [
      ./main.go
      ./go.mod
      ./go.sum
    ];
  };
  vendorHash = "sha256-EvpPZGItvElVzyf/cEhvZP+AyM5Yr4+SNAH5xavvEwM=";
  env.CGO_ENABLED = 0;
  ldflags = [ "-s" ];
}
