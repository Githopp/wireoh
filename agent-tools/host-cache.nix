# The Nix settings that give the lab VM the binary cache of its host:
# harmonia. A NixOS module calls this function with its `config` and passes
# the result to default.nix as `labNixSettings`.
#
# A host without harmonia gives an empty set. Then the VM does not know of a
# cache, waits for nothing, and gets everything from the internet. When
# harmonia is on but does not answer, Nix gives up after about one second and
# uses the internet, also in the middle of a download.
{ config, lib }:
let
  cache = config.services.harmonia.cache or { enable = false; };
in
lib.optionalAttrs cache.enable {
  # The VM reaches the localhost of its host at 10.0.2.2 (vm.nix). The port is
  # the last part of the address, for example of [::]:5000.
  extra-substituters = [
    "http://10.0.2.2:${lib.last (lib.splitString ":" cache.settings.bind)}"
  ];

  # The public keys that the host trusts. With only the key of cache.nixos.org
  # the VM refuses each package that the host has from another cache or has
  # built itself.
  extra-trusted-public-keys = config.nix.settings.trusted-public-keys;
}
