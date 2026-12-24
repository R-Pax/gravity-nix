# The generic desktop configuration shipped inside the installer image: a
# stock GNOME session on top of the platform module, with the boot staging
# and the first-boot login story handled here. It is deliberately boring so
# that users can copy their own configuration over and keep importing the
# platform module.
{ pkgs, ... }:

let
  uuids = import ./uuids.nix;

  # Refresh the files the ESP's GRUB redirect points at: the kernel, the
  # initrd and the native menuentry on the Boot partition. The entry is
  # written natively instead of as a BLS file because Fedora GRUB 2.12's BLS
  # parser ignores the devicetree key, so a BLS entry could never carry one.
  # The device tree is not staged here at all: the m1n1/u-boot chain passes
  # its own j773g control tree to the kernel, same as the reference Gravity
  # install. GRUB_BOOT_DIR lets the image build run this same script against
  # a staging tree instead of the mounted Boot partition.
  bootInstallHook = pkgs.writeShellScript "gravity-boot-install" ''
    set -euo pipefail
    # The switch-to-configuration hook has a minimal environment, so provide
    # the coreutils used below explicitly.
    export PATH="${pkgs.coreutils}/bin"
    toplevel="''${1:?expected the system toplevel as the first argument}"
    boot_dir="''${GRUB_BOOT_DIR:-/boot}"
    entry_dir="$boot_dir/gravity"

    mkdir -p "$entry_dir" "$boot_dir/grub2"
    install -m 0644 "$(readlink -f "$toplevel/kernel")" "$entry_dir/Image"
    install -m 0644 "$(readlink -f "$toplevel/initrd")" "$entry_dir/initrd"

    kernel_params="$(tr '\n' ' ' < "$toplevel/kernel-params")"

    cat > "$boot_dir/grub2/grub.cfg" <<EOF_GRUB
    set default=0
    set timeout=5
    menuentry 'NixOS 26.05 (Gravity kernel)' --id 'nixos' {
        search --no-floppy --fs-uuid --set=boot ${uuids.bootUuid}
        set root=\$boot
        linux /gravity/Image root=UUID=${uuids.rootUuid} rootfstype=btrfs rootflags=subvol=nixos,compress=zstd:1 rw init=$toplevel/init $kernel_params
        initrd /gravity/initrd
    }
    EOF_GRUB
  '';

in
{
  imports = [
    ./default.nix
    ./gnome-initial-setup.nix
  ];

  # The boot staging hook is the only bootloader integration NixOS needs;
  # the ESP-side chain is static and ships inside the installer zip.
  boot = {
    loader.external = {
      enable = true;
      installHook = bootInstallHook;
    };

    # Inherited from Gravity's own kernel command line; without it HDMI audio
    # stays silent on Apple Silicon hardware.
    kernelParams = [ "appledrm.hdmi_audio=1" ];
  };

  fileSystems = {
    "/" = {
      device = "/dev/disk/by-uuid/${uuids.rootUuid}";
      fsType = "btrfs";
      options = [
        "compress=zstd:1"
        "subvol=nixos"
        "x-systemd.growfs"
      ];
    };

    # Keep the separate home subvolume mounted before the desktop starts so the
    # account created during first boot is visible in the persistent home volume.
    "/home" = {
      neededForBoot = true;
      device = "/dev/disk/by-uuid/${uuids.rootUuid}";
      fsType = "btrfs";
      options = [
        "compress=zstd:1"
        "subvol=home"
      ];
    };

    "/boot" = {
      device = "/dev/disk/by-uuid/${uuids.bootUuid}";
      fsType = "ext4";
    };
  };

  services = {
    displayManager.gdm = {
      enable = true;
      # A desktop that suspends on its own while a user is setting it up is
      # more confusing than helpful, same as the NixOS installer media.
      autoSuspend = false;
    };
    desktopManager.gnome.enable = true;

    # PipeWire with the ALSA and PulseAudio shims. The kernel gates the
    # internal speakers behind the beatdropd speaker lease, so until the safety
    # stack ships through the platform module they stay silent by design.
    pulseaudio.enable = false;
    pipewire = {
      enable = true;
      alsa.enable = true;
      pulse.enable = true;
    };
  };

  # AccountsService creates the first user during GNOME Initial Setup. Mutable
  # users are required so that account and password changes survive rebuilds.
  users.mutableUsers = true;

  # Users copying their own configuration over expect a working flake CLI.
  nix.settings.experimental-features = [
    "nix-command"
    "flakes"
  ];

  i18n.defaultLocale = "en_US.UTF-8";

  system.stateVersion = "26.05";
}
