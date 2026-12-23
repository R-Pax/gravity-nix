# Image-specific Gravity platform choices. Keep these separate from the
# desktop and boot/filesystem choices in default-config.nix.
{ config, ... }:
{
  hardware.gravity = {
    enable = true;

    # The first j773g image does not qualify Gravity's audio tuning or
    # beatdropd services. Generic PipeWire remains available for headphones
    # and HDMI; built-in speaker/microphone policy is not enabled.
    audio.enable = false;

    # Power/sleep/restart, battery-limit, touchpad, udev, tmpfiles, and
    # sysctl quirks are not qualified for this first image.
    platform.enable = false;

    # Keep Gravity Mesa graphics, but do not enable the additional VA-API
    # decoder firmware/driver until it has been tested on j773g.
    video.enable = false;
    graphics.enable = true;

    firmware.loadFromEsp = true;
    firmware.update.enable = false;
  };

  # Make beatdropd available for a later qualified configuration without
  # enabling its services, udev rules, or WirePlumber policy.
  environment.systemPackages = [ config.hardware.gravity.packages.beatdropd ];
}
