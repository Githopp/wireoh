# The NixOS of the `lab` VM (lab.nix). It is the same small system
# for every project: the agent gets its tools inside the VM with
# `nix shell nixpkgs#<tool>`, not from this file.
#
# All paths of the VM state are relative: lab.sh starts the VM in the folder
# that the VM shares (the lab folder), so the state stays in its .lab/.
{ pkgs, ... }:
{
  networking.hostName = "lab";
  system.stateVersion = "26.11";

  microvm = {
    hypervisor = "qemu";
    vcpu = 4;
    # Not 2048: QEMU hangs with exactly 2 GiB on the microvm machine
    # (https://github.com/microvm-nix/microvm.nix/issues/171).
    mem = 4096;

    # The root file system is a disk image in .lab/, so tools that nix
    # installs, /var and the home of root stay until `lab destroy`. The
    # 20 GiB file is sparse: it takes only the space that the VM uses.
    volumes = [
      {
        image = ".lab/root.img";
        label = "lab-root";
        mountPoint = "/";
        size = 20480;
      }
    ];

    shares = [
      # The Nix store of the host, read-only. Paths that nix adds inside the
      # VM go to the overlay on the root disk (writableStoreOverlay).
      {
        proto = "9p";
        tag = "ro-store";
        source = "/nix/store";
        mountPoint = "/nix/.ro-store";
      }
      # The lab folder, read-write. 9p with securityModel "none": files that
      # root makes in /work belong to the owner of the lab on the host.
      {
        proto = "9p";
        tag = "work";
        source = ".";
        mountPoint = "/work";
      }
    ];
    writableStoreOverlay = "/nix/.rw-store";

    # QEMU user networking (NAT): internet without root, bridge or tap. The
    # VM reaches the localhost services of the host at 10.0.2.2, as the jail
    # that starts it reaches them.
    interfaces = [
      {
        type = "user";
        id = "lab-net";
        mac = "02:00:00:00:00:01";
      }
    ];

    # QMP socket: `lab down` (microvm-shutdown) stops the VM through it, and
    # lab.sh uses it to see whether the VM runs.
    socket = ".lab/qmp.sock";
  };

  # lab.sh connects over vsock: it gives the VM a free vsock CID at each
  # start, and the systemd ssh-generator of the VM then starts sshd on
  # vsock port 22. The key of root comes from the systemd credential
  # ssh.authorized_keys.root that lab.sh passes at start (tmpfiles
  # ssh-root-provision.conf writes it to /root/.ssh/authorized_keys).
  services.openssh = {
    enable = true;
    openFirewall = false;
    settings = {
      PasswordAuthentication = false;
      KbdInteractiveAuthentication = false;
      PermitRootLogin = "prohibit-password";
    };
  };

  nix.settings.experimental-features = [
    "nix-command"
    "flakes"
  ];

  environment.systemPackages = with pkgs; [
    curl
    git
  ];

  documentation.enable = false;
}
