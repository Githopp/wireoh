# services.wireoh: one WireGuard interface for each peer of this host. The
# reasons for the addresses, ports and names are in plan.md, under "Design".
{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.services.wireoh;
  inherit (config.networking) hostName;

  # The folder of private.key and private.key.next, made on each host. Not an
  # option: a path literal in the configuration could copy a key into the Nix
  # store.
  keyDir = "/var/lib/wireoh";

  # null when this host is not in the list. The assertion below reports that, so
  # nothing here may fail before it.
  self = cfg.machines.${hostName} or null;
  peers = lib.optionalAttrs (self != null) (removeAttrs cfg.machines [ hostName ]);

  interfaceOf = name: "${name}0";
  tunnelAddress = machine: "10.11.44.${toString machine.id}";
  # The port of the interface that leads to this machine, on every host.
  portTo = machine: 51820 + machine.id;

  roads.direct = {
    # 1500 of the LAN minus at most 80 bytes that WireGuard adds.
    mtu = 1420;
    endpoint = peer: "${peer.lanAddress}:${toString (portTo self)}";
  };

  # Shell lines that link the key of the interface. The public key in the list
  # decides which one it is: a rebuild with a new one takes private.key.next, and
  # a rollback takes private.key again. It is also in these lines so that a new
  # public key restarts the interface. networkd cannot run them, and NixOS
  # reports that.
  linkKey = interface: ''
    listed=${lib.escapeShellArg self.publicKey}
    used=
    for key in ${keyDir}/private.key ${keyDir}/private.key.next; do
      if [ -s "$key" ] && [ "$(wg pubkey < "$key")" = "$listed" ]; then
        used=$key
      fi
    done
    if [ -z "$used" ]; then
      echo "No key in ${keyDir} belongs to the publicKey of ${hostName} in the list, $listed." >&2
      echo "Run 'sudo wireoh-rotate' and put the key that it prints in the list." >&2
      exit 1
    fi
    mkdir -p /run/wireoh
    ln -sfn "$used" /run/wireoh/${interface}.key
    # The date of the key, for the reminder: users cannot look into ${keyDir}.
    touch -r "$used" /run/wireoh/key-made
  '';

  rotate = pkgs.writeShellApplication {
    name = "wireoh-rotate";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.wireguard-tools
    ];
    text = ''
      if [ "$(id -u)" -ne 0 ]; then
        echo "wireoh-rotate: run it with sudo" >&2
        exit 1
      fi
      umask 077
      mkdir -p ${keyDir}
      cd ${keyDir}

      # The next key of the last rotation is in use: it replaces the old key.
      if [ -s private.key.next ] && [ "$(wg pubkey < private.key.next)" = ${lib.escapeShellArg self.publicKey} ]; then
        mv -f private.key.next private.key
      fi
      # A next key that is not in use stays: the owner may have put it in the
      # list already.
      if [ ! -s private.key.next ]; then
        wg genkey > private.key.new
        mv -f private.key.new private.key.next
      fi

      echo "Put this publicKey of ${hostName} in the list, then rebuild all hosts:" >&2
      wg pubkey < private.key.next
    '';
  };

  # jj xqornoux: no reminder for GDM greeters
  forPeople = {
    ConditionUser = "!@system";
    ConditionGroup = "!gdm";
  };

  ids = lib.mapAttrsToList (_: machine: machine.id) cfg.machines;
  badIds = lib.filterAttrs (_: machine: machine.id < 1 || machine.id > 254) cfg.machines;

  # A WireGuard public key is 32 bytes. The restricted final significant
  # character requires zero pad bits, so non-canonical base64 is rejected.
  publicKeyPattern = "[A-Za-z0-9+/]{42}[AEIMQUYcgkosw048]=";
  publicKeys = lib.mapAttrsToList (_: machine: machine.publicKey) cfg.machines;
  badPublicKeys = lib.filterAttrs (
    _: machine: (builtins.match publicKeyPattern machine.publicKey) == null
  ) cfg.machines;

  # jj mzxwyunl: wg rejects others at runtime
  octet = "(25[0-5]|2[0-4][0-9]|1[0-9][0-9]|[1-9]?[0-9])";
  lanAddresses = lib.mapAttrsToList (_: machine: machine.lanAddress) cfg.machines;
  badLanAddresses = lib.filterAttrs (
    _: machine: (builtins.match "(${octet}\\.){3}${octet}" machine.lanAddress) == null
  ) cfg.machines;

  longNames = lib.filter (interface: lib.stringLength interface > 15) (
    map interfaceOf (lib.attrNames peers)
  );
in
{
  options.services.wireoh = {
    enable = lib.mkEnableOption "the WireGuard mesh of Wireoh";

    machines = lib.mkOption {
      default = { };
      description = ''
        The fleet: every machine by its `networking.hostName`, also this host.
        The list can be the same on all hosts, except for `road`.
      '';
      example = lib.literalExpression ''
        {
          alpha = {
            id = 1;
            publicKey = "<output of wg pubkey on alpha>";
            lanAddress = "192.168.100.99";
          };
          beta = {
            id = 2;
            publicKey = "<output of wg pubkey on beta>";
            lanAddress = "192.168.100.111";
          };
        }
      '';
      type = lib.types.attrsOf (
        lib.types.submodule {
          options = {
            id = lib.mkOption {
              type = lib.types.int;
              description = ''
                Unique number from 1 to 254. It gives the tunnel address
                `10.11.44.<id>`, and the port 51820 + `id` on which the other
                machines listen for this one.
              '';
            };
            publicKey = lib.mkOption {
              type = lib.types.singleLineStr;
              description = ''
                The WireGuard public key of the machine. `sudo wireoh-rotate` on
                that machine prints a new one.
              '';
            };
            lanAddress = lib.mkOption {
              type = lib.types.singleLineStr;
              description = "The fixed IPv4 address of the machine in the LAN.";
            };
            road = lib.mkOption {
              type = lib.types.enum (lib.attrNames roads);
              default = "direct";
              description = ''
                How the packets of this host reach the machine. That machine
                must use the same road to this host. `direct` goes to
                `lanAddress`. The entry of this host itself does not use it.
              '';
            };
          };
        }
      );
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = self != null;
        message = "services.wireoh.machines has no entry for this host, \"${hostName}\".";
      }
      {
        assertion = lib.allUnique ids;
        message = "services.wireoh.machines: two machines have the same id.";
      }
      {
        assertion = badIds == { };
        message = "services.wireoh.machines: the id must be from 1 to 254: ${lib.concatStringsSep ", " (lib.attrNames badIds)}.";
      }
      {
        assertion = badPublicKeys == { };
        message = "services.wireoh.machines: publicKey must be a canonical WireGuard public key: ${lib.concatStringsSep ", " (lib.attrNames badPublicKeys)}.";
      }
      {
        assertion = lib.allUnique publicKeys;
        message = "services.wireoh.machines: two machines have the same publicKey.";
      }
      {
        assertion = badLanAddresses == { };
        message = "services.wireoh.machines: lanAddress must be an IPv4 address: ${lib.concatStringsSep ", " (lib.attrNames badLanAddresses)}.";
      }
      {
        assertion = lib.allUnique lanAddresses;
        message = "services.wireoh.machines: two machines have the same lanAddress.";
      }
      {
        assertion = longNames == [ ];
        message = "services.wireoh.machines: the kernel allows 15 characters for the name of an interface: ${lib.concatStringsSep ", " longNames}.";
      }
    ];

    networking = {
      wireguard.interfaces = lib.mapAttrs' (
        name: peer:
        lib.nameValuePair (interfaceOf name) {
          ips = [ "${tunnelAddress self}/32" ];
          listenPort = portTo peer;
          inherit (roads.${peer.road}) mtu;
          privateKeyFile = "/run/wireoh/${interfaceOf name}.key";
          preSetup = linkKey (interfaceOf name);
          peers = [
            {
              inherit name;
              inherit (peer) publicKey;
              allowedIPs = [ "${tunnelAddress peer}/32" ];
              endpoint = roads.${peer.road}.endpoint peer;
            }
          ];
        }
      ) peers;

      hosts = lib.mapAttrs' (
        name: peer: lib.nameValuePair (tunnelAddress peer) [ (interfaceOf name) ]
      ) peers;

      networkmanager.unmanaged = map (name: "interface-name:${interfaceOf name}") (lib.attrNames peers);
    };

    # Keep tunnel traffic off other routes when no peer interface is available.
    # The more-specific /32 peer routes continue to take precedence while up.
    systemd.services.wireoh-fail-closed = {
      description = "Fail closed for Wireoh tunnel addresses";
      wantedBy = [ "multi-user.target" ];
      wants = [ "network-pre.target" ];
      before = [ "network-pre.target" ];
      # jj wspqvllx: route stays during a rebuild
      restartIfChanged = false;

      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        # Never replace another service's route. ExecStop only runs if
        # ExecStart succeeded, so a failed start cannot remove it either.
        ExecStart = "${pkgs.iproute2}/bin/ip route add unreachable 10.11.44.0/24 metric 1024";
        ExecStop = "${pkgs.iproute2}/bin/ip route del unreachable 10.11.44.0/24 metric 1024";
      };
    };

    environment.systemPackages = [ rotate ];

    # A notification on the desktop, every day until the key is changed.
    systemd.user.services.wireoh-key-reminder = {
      description = "Reminder to change an old WireGuard key of Wireoh";
      unitConfig = forPeople;
      serviceConfig.Type = "oneshot";
      path = [ pkgs.libnotify ];
      script = ''
        if [ -n "$(find /run/wireoh/key-made -mtime +365)" ]; then
          notify-send --urgency=critical "The WireGuard key of ${hostName} is older than a year" \
            "Run 'sudo wireoh-rotate', put the key that it prints in the list, and rebuild all hosts."
        fi
      '';
    };
    systemd.user.timers.wireoh-key-reminder = {
      description = "Reminder to change an old WireGuard key of Wireoh";
      wantedBy = [ "timers.target" ];
      unitConfig = forPeople;
      timerConfig = {
        # jj wnntmwus: desktop must be ready
        OnStartupSec = "10min";
        # jj wnntmwus: also after a suspend
        OnCalendar = "daily";
      };
    };
  };
}
