# The road `direct`: two machines reach each other, and a machine whose key is
# not in the list gets no answer.
let
  # The private key of a test machine is a hash of its name, made at boot. So
  # none is in the repository or the Nix store, and these public keys stay the
  # same.
  publicKeys = {
    alpha = "QeXJzbhHzDUrWMrlL/Gn8AyzSkpll3cqrqsxO+sAolk=";
    beta = "9d2y2xjhRojmI470ALVrPu69vnHQ5j44wtjwlu96JHo=";
    stranger = "gGy2is8Ziy43/pGqYOHWzt7BoGsolZ3E4XhrPuDuAxM=";
  };

  # A machine of the test with the fleet `ids`: { <name> = <id>; }.
  machine =
    ids:
    {
      config,
      lib,
      nodes,
      pkgs,
      ...
    }:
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

      systemd.services.test-key = {
        requiredBy = [ "sysinit.target" ];
        before = [ "sysinit.target" ];
        unitConfig.DefaultDependencies = false;
        after = [ "local-fs.target" ];
        path = [ pkgs.xxd ];
        serviceConfig.Type = "oneshot";
        script = ''
          umask 077
          mkdir -p /var/lib/wireoh
          printf 'wireoh test %s' ${config.networking.hostName} | sha256sum | cut -c1-64 \
            | xxd -r -p | base64 > /var/lib/wireoh/private.key
        '';
      };
    };

  fleet = {
    alpha = 1;
    beta = 2;
  };
in
{
  name = "wireoh-direct";

  nodes = {
    alpha = machine fleet;
    beta = machine fleet;
    # It takes the id of beta, so it knocks on a port where alpha listens, and
    # from the tunnel address that alpha expects there.
    stranger = machine {
      alpha = 1;
      stranger = 2;
    };
  };

  testScript = ''
    from datetime import timedelta

    # A full packet: 1392 bytes, 8 of ICMP and 20 of IP are the MTU of 1420.
    ping = "ping -c 1 -W 2 -M do -s 1392"

    start_all()
    alpha.wait_for_unit("wireguard-beta0.target")
    beta.wait_for_unit("wireguard-alpha0.target")
    stranger.wait_for_unit("wireguard-alpha0.target")

    with subtest("alpha and beta reach each other by name"):
        alpha.wait_until_succeeds(f"{ping} beta0", timeout=timedelta(minutes=1))
        beta.succeed(f"{ping} alpha0")

    with subtest("a machine with an unlisted key gets no answer"):
        stranger.fail("ping -c 10 -W 2 alpha0")
        # It did knock, and alpha sent nothing back, not even a handshake.
        received, sent = stranger.succeed("wg show alpha0 transfer").split()[1:]
        assert int(sent) > 0 and int(received) == 0, f"sent {sent}, received {received}"
        alpha.succeed(f"{ping} beta0")

    with subtest("only the key was missing"):
        alpha.succeed("wg set beta0 peer ${publicKeys.stranger} allowed-ips 10.11.44.2/32")
        stranger.wait_until_succeeds(f"{ping} alpha0", timeout=timedelta(minutes=1))
  '';
}
