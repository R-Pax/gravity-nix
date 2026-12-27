# Gravity Linux's KDE edition.
{
  imports = [ ./desktop.nix ];

  services = {
    displayManager.sddm = {
      enable = true;
      wayland.enable = true;
    };
    desktopManager.plasma6.enable = true;
  };
}
