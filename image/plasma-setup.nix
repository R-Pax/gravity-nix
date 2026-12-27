# KDE's first-boot wizard, which creates the first account. nixpkgs packages it
# without a module, and the package looks for its flag and tools in FHS paths.
{ config, pkgs, ... }:
let
  plasma-setup = pkgs.kdePackages.plasma-setup.overrideAttrs (old: {
    postPatch = (old.postPatch or "") + ''
      substituteInPlace config-plasma-setup.h.cmake files/plasma-setup.service.in \
        --replace-fail \''${KDE_INSTALL_FULL_SYSCONFDIR}/plasma-setup-done /etc/plasma-setup-done
      substituteInPlace src/auth/authhelper.cpp \
        --replace-fail 'QStringLiteral("/usr/sbin"),' 'QStringLiteral("/run/current-system/sw/bin"),'
    '';
  });
in
{
  # Only the polkit files: its wrapper already finds its pages, and a second copy repeats each one.
  environment.systemPackages = [
    (pkgs.linkFarm "plasma-setup-polkit" [
      {
        name = "share/polkit-1";
        path = "${plasma-setup}/share/polkit-1";
      }
    ])
  ];
  services.dbus.packages = [ plasma-setup ];

  systemd = {
    packages = [ plasma-setup ];
    services.plasma-setup.wantedBy = [ "multi-user.target" ];
    tmpfiles.packages = [ plasma-setup ];
  };

  # The wizard's user is a system user, below SDDM's autologin UID floor.
  security.pam.services.sddm-autologin.rules.auth.plasma-setup = {
    order = config.security.pam.services.sddm-autologin.rules.auth.sddm-autologin-user.order - 1;
    control = "sufficient";
    modulePath = "${config.security.pam.package}/lib/security/pam_succeed_if.so";
    settings.quiet = true;
    args = [
      "user"
      "="
      "plasma-setup"
    ];
  };

  users = {
    users.plasma-setup = {
      isSystemUser = true;
      group = "plasma-setup";
      description = "Plasma Setup";
      home = "/run/plasma-setup";
      useDefaultShell = true;
    };
    groups.plasma-setup = { };
  };
}
