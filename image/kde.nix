# Gravity Linux's KDE edition.
{
  imports = [
    ./desktop.nix
    ./plasma-setup.nix
  ];

  services = {
    displayManager.sddm = {
      enable = true;
      wayland.enable = true;
    };
    desktopManager.plasma6.enable = true;
  };
}
