# The rotation of a WireGuard key: `wireoh-rotate`, the rebuild that takes the
# new key into use, the rollback, and the reminder.
let
  inherit (import ./machine.nix) machine publicKeys;

  node =
    { lib, ... }:
    {
      imports = [
        (machine {
          alpha = 1;
          beta = 2;
        })
      ];

      # The system after the owner has put the next key of beta in the list.
      specialisation.rotated.configuration = {
        services.wireoh.machines.beta.publicKey = lib.mkForce publicKeys."beta next";
      };
    };
in
{
  name = "wireoh-rotate";

  nodes = {
    alpha =
      { pkgs, ... }:
      {
        imports = [ node ];

        # A desktop, as far as the reminder sees it.
        users.users.one = {
          isNormalUser = true;
          linger = true;
        };
        # jj xqornoux: same as in gdm.nix
        users.groups.gdm = { };
        users.users.gdm-greeter = {
          isSystemUser = true;
          uid = 60578;
          group = "gdm";
          linger = true;
        };
        systemd.user.services.notifications = {
          wantedBy = [ "default.target" ];
          script = ''
            exec ${pkgs.python3.withPackages (ps: [ ps.python-dbusmock ])}/bin/python3 -u \
              -m dbusmock --template notification_daemon
          '';
        };
      };
    beta = node;
  };

  testScript =
    { nodes, ... }:
    ''
      from datetime import timedelta

      minute = timedelta(minutes=1)
      ping = "ping -c 1 -W 2 -M do -s 1392"
      key = "/var/lib/wireoh/private.key"
      old_key = "${publicKeys.beta}"
      new_key = "${publicKeys."beta next"}"
      alpha_system = "${nodes.alpha.system.build.toplevel}"
      beta_system = "${nodes.beta.system.build.toplevel}"


      def switch(machine, system):
          machine.succeed(f"{system}/bin/switch-to-configuration test")


      def key_in_use():
          return beta.succeed("wg show alpha0 public-key").strip()


      def public_key(file):
          return beta.succeed(f"wg pubkey < {file}").strip()


      def alpha_ignores_beta():
          beta.fail("ping -c 10 -W 2 alpha0")
          received, sent = beta.succeed("wg show alpha0 transfer").split()[1:]
          assert int(sent) > 0 and int(received) == 0, f"sent {sent}, received {received}"


      start_all()
      alpha.wait_for_unit("wireguard-beta0.target")
      beta.wait_for_unit("wireguard-alpha0.target")
      beta.wait_until_succeeds(f"{ping} alpha0", timeout=minute)

      with subtest("wireoh-rotate makes the next key and leaves the tunnel alone"):
          printed = beta.succeed("wireoh-rotate").strip()
          assert printed == public_key(f"{key}.next") != old_key
          assert beta.succeed(f"stat -c '%a %U' {key}.next").strip() == "600 root"
          # Again, before the rebuild: the same key, it can be in the list already.
          assert beta.succeed("wireoh-rotate").strip() == printed
          assert key_in_use() == old_key
          beta.succeed(f"{ping} alpha0")

      # The list of the rotated systems was built before this test, so it needs a
      # next key that is known.
      beta.succeed(f"test-key 'beta next' > {key}.next")

      with subtest("the rebuild of beta takes the next key"):
          switch(beta, f"{beta_system}/specialisation/rotated")
          assert key_in_use() == new_key
          alpha_ignores_beta()

      with subtest("the rebuild of alpha closes the gap"):
          switch(alpha, f"{alpha_system}/specialisation/rotated")
          beta.wait_until_succeeds(f"{ping} alpha0", timeout=minute)
          alpha.succeed(f"{ping} beta0")

      with subtest("a rollback takes the old key, and alpha does not answer it"):
          switch(beta, beta_system)
          assert key_in_use() == old_key
          alpha_ignores_beta()
          switch(beta, f"{beta_system}/specialisation/rotated")
          beta.wait_until_succeeds(f"{ping} alpha0", timeout=minute)

      with subtest("the next rotation drops the old key"):
          printed = beta.succeed("wireoh-rotate").strip()
          assert public_key(key) == new_key
          assert printed == public_key(f"{key}.next") not in (old_key, new_key)
          beta.succeed("systemctl restart wireguard-alpha0.service")
          beta.wait_until_succeeds(f"{ping} alpha0", timeout=minute)

      with subtest("the interface does not start without the key of the list"):
          beta.succeed(f"rm {key}")
          beta.fail("systemctl restart wireguard-alpha0.service")
          beta.succeed("journalctl -u wireguard-alpha0.service | grep 'No key in /var/lib/wireoh belongs'")

      with subtest("the reminder comes when the key is older than a year"):
          remind = "systemctl --user --machine=one@ start wireoh-key-reminder.service"
          notified = "journalctl _SYSTEMD_USER_UNIT=notifications.service | grep 'older than a year'"
          alpha.wait_for_unit("notifications.service", "one")
          alpha.wait_for_unit("wireoh-key-reminder.timer", "one")
          alpha.succeed(remind)
          alpha.fail(notified)
          alpha.succeed(f"touch -d '400 days ago' {key}")
          alpha.succeed("systemctl restart wireguard-beta0.service")
          alpha.succeed(remind)
          alpha.wait_until_succeeds(notified, timeout=minute)

      with subtest("the login screen gets no reminder"):
          alpha.wait_for_unit("default.target", "gdm-greeter")
          greeter = "systemctl --user --machine=gdm-greeter@"
          assert alpha.execute(f"{greeter} is-active wireoh-key-reminder.timer")[1].strip() == "inactive"

      with subtest("the reminder comes on the next day, also after a suspend"):
          last_run = "systemctl --user --machine=one@ show -P InvocationID wireoh-key-reminder.service"
          before = alpha.succeed(last_run).strip()
          # jj wnntmwus: looks like a resume
          alpha.succeed("date -s '+2 days'")
          alpha.wait_until_succeeds(f"test \"$({last_run})\" != '{before}'", timeout=minute)
    '';
}
