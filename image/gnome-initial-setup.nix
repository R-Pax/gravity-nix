# GNOME Initial Setup on the pinned NixOS 26.05 modules. The upstream module
# disables the GDM-side wizard and its package skips account creation, so this
# module replaces that wiring and lets the first boot create the user instead
# of shipping a fixed account.
{ config, lib, pkgs, ... }:

let
  # GDM 50.3 only searches its own data directory for session files. Search
  # the XDG data directories as upstream GDM does so the Nix store session is
  # visible instead of hiding the wizard behind a missing session file.
  gdmSessionPathPatch = ./gdm-initial-setup-session-path.patch;

  # NixOS owns the software page and manages locale and timezone according to
  # its own settings. Keep Account and Password visible so AccountsService can
  # create the chosen user and home during first boot.
  skippedPages =
    [ "software" ]
    ++ lib.optional (!config.i18n.imperativeLocale) "language"
    ++ lib.optional (config.time.timeZone != null) "timezone";
  vendorConf = ''
    [pages]
    skip=${lib.concatStringsSep ";" skippedPages}
  '';

  defaultUserGroups = [ "wheel" "networkmanager" "video" "audio" "input" ];

  # Match the shell-path handling used by the NixOS user module so a custom
  # default shell remains valid in the generated useradd defaults.
  shellPath = shell:
    if lib.types.shellPackage.check shell then
      "/run/current-system/sw${shell.shellPath}"
    else if lib.types.package.check shell then
      throw "${shell} is not a shell package"
    else
      shell;

  # AccountsService creates the first user through useradd, so declarative
  # extraGroups do not apply to it. Set shadow's standard GROUPS default so
  # the chosen user gets the desktop's required supplementary groups.
  defaultUseradd = pkgs.writeText "useradd" ''
    GROUP=100
    HOME=${config.users.defaultUserHome}
    SHELL=${shellPath config.users.defaultUserShell}
    GROUPS=${lib.concatStringsSep "," defaultUserGroups}
  '';

  # The PAM submodule folds settings into args. mkForce therefore replaces
  # both that list and the original gdm-only arguments, so retain GDM's audit
  # and quiet-success options explicitly when changing the group.
  initialSetupPamArgs = lib.mkForce [
    "audit"
    "quiet_success"
    "user"
    "ingroup"
    "gdm:gnome-initial-setup"
  ];
in
{
  nixpkgs.overlays = [
    (final: prev: {
      gdm = prev.gdm.overrideAttrs (old: {
        patches = (old.patches or [ ]) ++ [ gdmSessionPathPatch ];
      });

      gnome-initial-setup = prev.gnome-initial-setup.overrideAttrs (old: {
        # Use the administrator-provided vendor.conf rather than nixpkgs'
        # account-skipping file, and use the separate session control binary.
        mesonFlags =
          prev.lib.filter
            (flag: !prev.lib.hasPrefix "-Dvendor-conf-file=" flag)
            (old.mesonFlags or [ ])
          ++ [ "--sysconfdir=/etc" ];
        postPatch = (old.postPatch or "") + ''
          substituteInPlace data/gnome-initial-setup.service.in \
            --replace-fail '@libexecdir@/gnome-session-ctl' '${final.gnome-session-ctl}/libexec/gnome-session-ctl'
        '';
      });
    })
  ];

  # The pinned module creates the GDM stamp and a non-template target that
  # prevents the upstream session template from starting. Disable it and
  # recreate only the required wiring below.
  services.gnome.gnome-initial-setup.enable = false;

  services.displayManager.gdm.extraPackages = [
    pkgs.gnome-initial-setup
  ];

  environment.systemPackages = [
    pkgs.gnome-initial-setup
  ];
  systemd.packages = [
    pkgs.gnome-initial-setup
  ];
  systemd.user.targets."gnome-session".wants = [
    "gnome-initial-setup-first-login.service"
  ];
  systemd.user.targets."graphical-session-pre".wants = [
    "gnome-initial-setup-copy-worker.service"
  ];
  programs.dconf.profiles.gnome-initial-setup.databases = [
    "${pkgs.gnome-initial-setup}/share/gnome-initial-setup/initial-setup-dconf-defaults"
  ];

  users = {
    # AccountsService must be able to add the first user during setup.
    mutableUsers = true;
    groups.gnome-initial-setup = { };
    users.gnome-initial-setup = {
      isSystemUser = true;
      group = "gnome-initial-setup";
      home = "/run/gdm/home/gnome-initial-setup";
      description = "GNOME Initial Setup user";
    };
  };

  environment.etc."gnome-initial-setup/vendor.conf".text = vendorConf;
  environment.etc."default/useradd".source = lib.mkForce defaultUseradd;

  # The initial-setup session runs as its dedicated user, not as gdm. Override
  # only the three existing rule arguments instead of replacing the PAM stack.
  security.pam.services.gdm-launch-environment.rules =
    lib.mkIf config.services.displayManager.gdm.enable {
      auth.gdm-user.args = initialSetupPamArgs;
      account.gdm-user.args = initialSetupPamArgs;
      session.gdm-user.args = initialSetupPamArgs;
    };
}
