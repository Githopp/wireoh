# jj wspqvllx: no leak during a rebuild
let
  inherit (import ./machine.nix) machine;

  fleet = {
    alpha = 1;
    beta = 2;
  };
in
{
  name = "wireoh-rebuild";

  nodes = {
    alpha = machine fleet;
    beta = {
      imports = [ (machine fleet) ];

      # jj wspqvllx: stands for a nixpkgs update
      specialisation.updated.configuration.systemd.services = {
        wireoh-fail-closed.environment.UPDATED = "1";
        wireguard-alpha0.environment.UPDATED = "1";
      };
    };
  };

  testScript =
    { nodes, ... }:
    ''
      from datetime import timedelta

      minute = timedelta(minutes=1)
      updated = "${nodes.beta.system.build.toplevel}/specialisation/updated"
      watch = "while :; do ip route get 10.11.44.1 2>&1 | head -n 1; done > /tmp/routes"

      beta.start()
      beta.wait_for_unit("wireguard-alpha0.target")
      beta.succeed("ip route replace default via ${nodes.alpha.networking.primaryIPAddress} dev eth1")

      with subtest("a rebuild that changes every unit sends nothing outside the tunnel"):
          beta.succeed(f"systemd-run --unit=watch --setenv=PATH=$PATH sh -c '{watch}'")
          beta.wait_until_succeeds("grep 'dev alpha0' /tmp/routes", timeout=minute)
          beta.succeed(f"{updated}/bin/switch-to-configuration test")
          beta.wait_until_succeeds("tail -n 1 /tmp/routes | grep 'dev alpha0'", timeout=minute)
          beta.succeed("systemctl stop watch")
          # jj wspqvllx: the interface was away
          beta.succeed("grep 'No route to host' /tmp/routes")
          beta.fail("grep 'dev eth' /tmp/routes")
    '';
}
