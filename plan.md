# Wireoh: Plan

## Status

From the talk on 30.12.2026. Step 2 of the Rollout is done: `nix/module.nix` with the road `direct` and the key
rotation, and the VM tests `nix/tests/direct.nix` and `nix/tests/rotate.nix`. It does not run on a real machine yet.
The step 4 system changes are prepared in the wireoh-reviewed workspace. Both hosts evaluated with a local input.
Publish the module before locking the GitHub input. Steps 1, 3 and the live checks in step 5 still need owner verification.

This plan replaces `~/nixos_system_flake/switch_to_iroh-interface.md`, called "the old plan" below.

## Problem

- With rayfish, the membership lives outside of Nix: in a coordinator, and in an invitation file that expires every
  year.
- `iroh-interface` (`~/projects/iroh-interface`, a fork of rayfish) would fix that. But it is about 75,000 lines of
  Rust, it runs as root, and it needs patched forks of iroh.
- Nix asks the other machine directly. When beta is off, every rebuild waits and prints errors.

## Goals

- WireGuard is the trust, iroh is only the road. The road can change without a change of keys, addresses or names.
- One interface per peer, named after it: `beta0` on alpha, `alpha0` on beta.
- The fleet is a list of machines and their public keys in Nix.
- A rebuild with beta off prints no errors.
- A small stack: NixOS options, the WireGuard of the kernel, and one small daemon.

## Non-Goals

- Exit node, Tor, Magic DNS, invitations, IPv6 inside the tunnel, a relay of our own.
- Turning on the NixOS firewall. Both hosts have it off, and it stays a change of its own.

## Decision

A project of its own, with a NixOS module, the router for the Nix cache, and later the iroh daemon. The system flake
takes it as a flake input.

First WireGuard goes directly over the LAN. That needs no code of our own and is enough to remove rayfish. Then iroh
comes as a second road, for machines that are not at home.

No ready tool does this. `dumbpipe` 0.39.0 forwards TCP and Unix sockets, but no UDP.

## Design

### Fleet list

Each machine has an `id`, a WireGuard public key, a LAN address, and later an iroh endpoint id.

|                                  | alpha            | beta              |
| -------------------------------- | ---------------- | ----------------- |
| `id`                             | 1                | 2                 |
| Tunnel address                   | `10.11.44.1`     | `10.11.44.2`      |
| LAN address                      | `192.168.100.99` | `192.168.100.111` |
| Its interface to the other       | `beta0`          | `alpha0`          |
| WireGuard port of that interface | 51822            | 51821             |

- The network is `10.11.44.0/24`. It is private, and it is outside of `10.64.0.0/10`, which Mullvad uses itself. Not
  `11.44.0.0/24`: `11.0.0.0/8` is public address space. Mullvad would block it, and with the interface down the packets
  would go out to the internet unencrypted.
- An interface listens on 51820 + the `id` of its peer. So the endpoint of a peer is its LAN address and 51820 + the own
  `id`: alpha reaches beta at `192.168.100.111:51821`.
- `allowedIPs` is only the `/32` of that peer.
- Reject duplicate or malformed public keys and LAN addresses.
- An unreachable route for the /24 catches traffic when a peer /32 disappears. A rebuild never restarts its unit,
  because without both routes the packets would leave outside of the tunnel.
- `networking.hosts` gives the peer the name of its interface, so `ssh one@beta0` works on alpha.
- The private key is made on each host, in `/var/lib/wireoh/`. It never enters a repository or the Nix store. All
  interfaces of a host use the same key.
- The kernel allows 15 characters for the name of an interface.

### Key Rotation

- `sudo wireoh-rotate` makes `private.key.next` and prints its public key. The tunnel does not change. The owner puts
  the public key in the list and rebuilds all hosts.
- The interface takes the key that belongs to the public key of its host in the list. So the rebuild switches the key,
  and a rollback goes back to the old one. The next rotation deletes the old key. Without a key that fits, the interface
  does not start and says why.
- The tunnel is down between the two rebuilds. So do it at home, and use the LAN address for SSH, not `beta0`.
- A timer of the user shows a notification every day when the key is older than a year.
- It is not automatic. The public keys are no secret, but who can change the list decides who is in. A host that rotates
  alone would need the right to change the system flake and to rebuild both hosts. WireGuard changes the keys that
  encrypt the traffic about every 2 minutes anyway.

### Road

A setting for each pair of machines. Both ends must use the same one.

- `direct`: the endpoint is the LAN address. MTU 1420.
- `iroh`: the endpoint is a port on `127.0.0.1` where the daemon listens. MTU 1120: a QUIC datagram holds only about
  1160 bytes until iroh has found out more about the path, and WireGuard adds 32 bytes to each packet. This is also why
  there is no IPv6 in the tunnel, which needs an MTU of 1280.

### Daemon `wireoh`

Rust, with iroh 1.7 from crates.io and no forks.

- One UDP socket per peer on `127.0.0.1`, connected to the local WireGuard port, so that no other local program can use
  it. One WireGuard packet is one QUIC datagram.
- The machine with the lower endpoint id dials, the other one accepts. It refuses every id that is not in the list. When
  the connection breaks, it dials again, with a growing pause of at most 30 seconds.
- The LAN address from the list is a hint for iroh, so the road also works at home without internet.
- It has its own iroh key, made at the first start. Nobody has to trust this key: with a wrong one there is no
  connection, but nobody can read or fake traffic.
- It runs as a user of its own, without capabilities.
- iroh offers every address of the machine to the other side, also the one in the tunnel. Then it could send its
  connection through its own tunnel, and that hangs. So nftables drops the packets of this user on the peer interfaces.
  Give the user a fixed uid: the check of the rules at build time probably does not know user names.
- The buffer for outgoing datagrams is 1 MiB by default. That can add delay on a slow line. Choose a smaller one by
  measuring.
- Size limit: about 500 lines without tests. Above that, stop and ask the owner.

### Cache router `wireoh-cache`

- The router of `~/projects/iroh-interface/irohif-cache`, with its `StaticPeers`. `daemon.rs` and the dependency
  `irohif-proto` go away. The code is under MPL-2.0: keep the license.
- It needs no check of who is online. It leaves out a peer that does not answer for a while (`silent_peer_pause_ms`).
- Nix asks `http://127.0.0.1:5005` instead of the peers. In `modules/nixos-mesh-cache.nix` of the system flake,
  `connect-timeout = 5` and `download-attempts = 1` go away with that. They were there for offline peers. harmonia and
  the signing keys stay.

### Security

- WireGuard alone decides who is in. A machine without a listed key gets no answer.
- A hacked daemon can block traffic, and it sees who talks to whom and when. It cannot read the traffic.
- The public relays and the DNS of iroh see the same: endpoint ids and IP addresses. rayfish uses them today as well.
- The system flake filters incoming Wireoh traffic with nftables. It allows replies, ICMP and the TCP and UDP ports
  listed for rayfish. Move those port lists to independent options before removing rayfish in step 7.

### Mullvad

Its "local network sharing" allows the private ranges, and it is on for alpha (checked on 30.12.2026). So the tunnel
should need no conntrack mark, unlike rayfish with its `200::/7`. Test it with Mullvad connected.

## Validation

- VM test, `direct`: ping works in both directions. A machine with a key that is not in the list gets no answer.
- VM test, key rotation: the rebuild takes the new key, and the old key gets no answer after it. A rollback takes the
  old key again. The reminder comes when the key is older than a year, also after a suspend, but not on the login
  screen.
- VM test, rebuild: while the interface restarts, no packet for a peer takes the default route.
- VM tests, `iroh`: a ping with full packets of 1120 bytes, a path through a relay only, a restart of the daemon, and no
  packet of the daemon on `beta0`.
- Real machines: `ssh one@beta0` and Moonlight to `beta0`, both also with Mullvad connected.
- A rebuild takes paths from beta. With beta off, it prints no errors.
- `iperf3`, and Moonlight under load: `direct` against `iroh`.

## Rollout

1. **Owner, soon:** renew the cache signing keys. Run `ray-rotate cache`, rebuild both hosts, then run
   `ray-rotate cache finish`. On 26.12.2026 an agent printed both private keys into its conversation, so they have left
   the machine.
2. **Agent:** build the NixOS module with the road `direct` and the key rotation, and their VM tests.
3. **Owner:** push this project to GitHub. Make the WireGuard keys on both hosts. Give both machines a fixed address in
   the router. Run `mullvad lan get` on beta.
4. **Agent:** wire it into the system flake, next to rayfish. The two use different addresses and ports. Also:
   - `modules/nixos-mesh-cache.nix`: the nftables table `mesh-cache` also accepts `alpha0` and `beta0`.
   - `hosts/beta/configuration.nix`: `ui.allowed_networks` of Moonshine also gets `10.11.44.0/24`.
5. **Owner:** rebuild both hosts and do the checks for real machines.
6. **Agent:** build `wireoh-cache`, and point Nix at it.
7. **Agent, after two weeks without problems:** remove rayfish, its invitation and `ray-rotate new`. Keep
   `ray-rotate cache`, because the cache still needs its signing keys. Then delete the old plan, but first move its open
   steps for the owner to another place: the files in `/etc` that belong to `one`, the copies `/pwd.kdbx` and
   `/pwd.kdbx.tmp`, the folder `/etc/irohif`, and the firewall. From here until step 8, the mesh works only at home.
8. **Agent:** build the daemon and the VM tests for `iroh`. **Owner:** change the road on both hosts together, and test
   it from outside.

Way back: until step 7, use rayfish. After step 8, set the road to `direct`.

## Open Decisions

- The phone. The WireGuard app reaches a machine only when its UDP port is open to the phone. It does not work over
  iroh. Decide it together with the factory.
- Do alpha and beta stay on `direct` at home? Decide it after the measurement in step 8.

## Implementation Prompt

For step 2:

> Work in `~/projects/wireoh`. Read `AGENTS.md` and `plan.md`. Do step 2 of the Rollout, and nothing else.
>
> Add `nixosModules.default` to `flake.nix`: the module `services.wireoh` in `nix/module.nix`, built on
> `networking.wireguard.interfaces`. It takes the fleet list and finds its own entry by `networking.hostName`. From the
> list it makes the interfaces, addresses, ports and names of the plan. The option `road` has only the value `direct`
> for now. Add assertions: the ids are unique and between 1 and 254, the own host is in the list, and no interface name
> is longer than 15 characters. Tell NetworkManager to leave the interfaces alone.
>
> Add the VM test for `direct` from Validation in `nix/tests/direct.nix`, as a flake check. Set the `description` of
> `flake.nix`, and add the test to its `commands`. Leave the banner as it is.
>
> Write no Rust yet. Do not push, do not run `rebuild`, do not change other repositories, and never print a private key.
> Done when `nix flake check` passes. Then update the Status of `plan.md`, and give the owner the commands for step 3.
> Note that the shell of the owner is fish.
