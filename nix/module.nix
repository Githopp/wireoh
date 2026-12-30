# services.wireoh: one WireGuard interface for each peer of this host. The
# reasons for the addresses, ports and names are in plan.md, under "Design".
{ config, lib, ... }:

let
  cfg = config.services.wireoh;

  # Made by the owner on each host. Not an option: a path literal in the
  # configuration could copy the key into the Nix store.
  privateKeyFile = "/var/lib/wireoh/private.key";

  # null when this host is not in the list. The assertion below reports that, so
  # nothing here may fail before it.
  self = cfg.machines.${config.networking.hostName} or null;
  peers = lib.optionalAttrs (self != null) (removeAttrs cfg.machines [ config.networking.hostName ]);

  interfaceOf = name: "${name}0";
  tunnelAddress = machine: "10.11.44.${toString machine.id}";
  # The port of the interface that leads to this machine, on every host.
  portTo = machine: 51820 + machine.id;

  roads.direct = {
    # 1500 of the LAN minus at most 80 bytes that WireGuard adds.
    mtu = 1420;
    endpoint = peer: "${peer.lanAddress}:${toString (portTo self)}";
  };

  ids = lib.mapAttrsToList (_: machine: machine.id) cfg.machines;
  badIds = lib.filterAttrs (_: machine: machine.id < 1 || machine.id > 254) cfg.machines;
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
              description = "The WireGuard public key of the machine.";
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
        message = "services.wireoh.machines has no entry for this host, \"${config.networking.hostName}\".";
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
          inherit privateKeyFile;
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
  };
}
