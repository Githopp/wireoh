# What the VM tests share: a machine with the module, and its test key.
rec {
  # The private key of a test machine is a hash of its name, made by `test-key`
  # in the VM. So none is in the repository or the Nix store, and these public
  # keys stay the same.
  publicKeys = {
    alpha = "QeXJzbhHzDUrWMrlL/Gn8AyzSkpll3cqrqsxO+sAolk=";
    beta = "9d2y2xjhRojmI470ALVrPu69vnHQ5j44wtjwlu96JHo=";
    "beta next" = "J9+LAq5vSokl/+CX/nJoo+EQqKwoyQWcsPCIOWYIZUQ=";
    stranger = "gGy2is8Ziy43/pGqYOHWzt7BoGsolZ3E4XhrPuDuAxM=";
  };

  # A machine with the fleet `ids`: { <name> = <id>; }.
  machine =
    ids:
    {
      config,
      lib,
      nodes,
      pkgs,
      ...
    }:
    let
      testKey = pkgs.writeShellApplication {
        name = "test-key";
        runtimeInputs = [ pkgs.xxd ];
        text = ''
          printf 'wireoh test %s' "$1" | sha256sum | cut -c1-64 | xxd -r -p | base64
        '';
      };
    in
    {
      imports = [ ../module.nix ];

      # As on the real hosts: WireGuard alone decides who is in.
      networking.firewall.enable = false;

      services.wireoh = {
        enable = true;
        machines = lib.mapAttrs (name: id: {
          inherit id;
          publicKey = publicKeys.${name};
          lanAddress = nodes.${name}.networking.primaryIPAddress;
        }) ids;
      };

      environment.systemPackages = [ testKey ];

      systemd.services.test-key = {
        requiredBy = [ "sysinit.target" ];
        before = [ "sysinit.target" ];
        unitConfig.DefaultDependencies = false;
        after = [ "local-fs.target" ];
        path = [ testKey ];
        serviceConfig = {
          Type = "oneshot";
          # Only once: a switch must not put the first key back.
          RemainAfterExit = true;
        };
        script = ''
          umask 077
          mkdir -p /var/lib/wireoh
          test-key ${config.networking.hostName} > /var/lib/wireoh/private.key
        '';
      };
    };
}
