# The road `direct`: two machines reach each other, and a machine whose key is
# not in the list gets no answer.
let
  inherit (import ./machine.nix) machine publicKeys;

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

    with subtest("a stopped interface fails closed"):
        # The /32 peer route wins while the interface is up.
        beta.succeed("ip route get 10.11.44.1 | grep 'dev alpha0'")
        beta.succeed("systemctl stop wireguard-alpha0.service")
        # Once that /32 route is withdrawn, the /24 fallback rejects the packet.
        beta.succeed("ip route show type unreachable | grep -F '10.11.44.0/24'")
        beta.fail("ip route get 10.11.44.1")
        beta.succeed("systemctl restart wireguard-alpha0.target")
        beta.wait_until_succeeds("ip route get 10.11.44.1 | grep 'dev alpha0'")
  '';
}
