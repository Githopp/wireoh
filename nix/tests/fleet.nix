# Check invalid fleets during evaluation, before WireGuard starts.
{ pkgs, lib }:
let
  inherit (import ./machine.nix) publicKeys;
  machine = id: publicKey: {
    inherit id publicKey;
    lanAddress = "192.168.100.${toString id}";
    road = "direct";
  };

  validWithBeta =
    changes:
    let
      module = import ../module.nix {
        inherit pkgs lib;
        config = {
          networking.hostName = "alpha";
          services.wireoh = {
            enable = true;
            machines = {
              alpha = machine 1 publicKeys.alpha;
              beta = machine 2 publicKeys.beta // changes;
            };
          };
        };
      };
    in
    lib.all (check: check.assertion) module.config.content.assertions;
in
assert validWithBeta { };
assert !validWithBeta { publicKey = publicKeys.alpha; };
assert !validWithBeta { publicKey = "malformed"; };
# The last significant character must have zero padding bits.
assert !validWithBeta { publicKey = builtins.substring 0 42 publicKeys.beta + "B="; };
assert validWithBeta { lanAddress = "10.0.200.255"; };
assert !validWithBeta { lanAddress = "192.168.100.1"; };
assert !validWithBeta { lanAddress = "192.168.100.1111"; };
assert !validWithBeta { lanAddress = "192.168.100.256"; };
assert !validWithBeta { lanAddress = "192.168.100"; };
assert !validWithBeta { lanAddress = "beta.lan"; };
pkgs.runCommand "wireoh-fleet" { } "touch $out"
