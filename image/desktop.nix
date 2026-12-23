# Desktop choices for the j773g image. Hardware platform policy lives in
# platform.nix; boot, filesystems, and image metadata live in default-config.nix.
{
  services = {
    displayManager.gdm = {
      enable = true;
      autoSuspend = false;
    };
    desktopManager.gnome.enable = true;

    # Audio tuning is deliberately disabled in platform.nix. Generic PipeWire
    # remains available for headphones/HDMI and later qualified audio setup.
    pulseaudio.enable = false;
    pipewire = {
      enable = true;
      alsa.enable = true;
      pulse.enable = true;
    };
  };
}
