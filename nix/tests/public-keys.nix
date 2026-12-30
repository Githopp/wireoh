# Check invalid fleets during evaluation, before WireGuard starts.
{ pkgs, lib }:
let
  inherit (import ./machine.nix) publicKeys;
  machine = id: publicKey: {
    inherit id publicKey;
    lanAddress = "192.168.100.${toString id}";
    road = "direct";
  };

  validWithBetaKey =
    key:
    let
      module = import ../module.nix {
        inherit pkgs lib;
        config = {
          networking.hostName = "alpha";
          services.wireoh = {
            enable = true;
            machines = {
              alpha = machine 1 publicKeys.alpha;
              beta = machine 2 key;
            };
          };
        };
      };
    in
    lib.all (check: check.assertion) module.config.content.assertions;
in
assert validWithBetaKey publicKeys.beta;
assert !validWithBetaKey publicKeys.alpha;
assert !validWithBetaKey "malformed";
# The last significant character must have zero padding bits.
assert !validWithBetaKey (builtins.substring 0 42 publicKeys.beta + "B=");
pkgs.runCommand "wireoh-public-keys" { } "touch $out"
