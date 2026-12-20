{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.hardware.gravity.widevine;
in
{
  options.hardware.gravity.widevine = {
    enable = lib.mkEnableOption "Widevine in Firefox, for DRM-protected video";
  };

  config = lib.mkIf cfg.enable {
    environment.sessionVariables.MOZ_GMP_PATH = [
      "${pkgs.widevine-cdm}/gmp-widevinecdm/system-installed"
    ];

    # widevine-installer's gmpwidevine.js
    programs.firefox.policies.Preferences =
      lib.mapAttrs
        (_: value: {
          Value = value;
          Status = "default";
        })
        {
          "media.gmp-widevinecdm.version" = "system-installed";
          "media.gmp-widevinecdm.visible" = true;
          "media.gmp-widevinecdm.enabled" = true;
          "media.gmp-widevinecdm.autoupdate" = false;
          "media.eme.enabled" = true;
          "media.eme.encrypted-media-encryption-scheme.enabled" = true;
        };
  };
}
