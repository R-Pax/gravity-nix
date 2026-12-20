{
  steam,
  buildFHSEnv,
  steam-gravity-unwrapped,
  mesa-fex-guest,
}:

steam.override {
  steam-unwrapped = steam-gravity-unwrapped;

  buildFHSEnv =
    args:
    buildFHSEnv (
      args
      // {
        # nixpkgs' Steam adds glibc_multi, which only exists on x86.
        targetPkgs = pkgs: args.targetPkgs (pkgs // { glibc_multi = pkgs.glibc; });

        # Valve's FEX tool uses this x86 Mesa tree as a sysroot, so it is
        # linked whole instead of being merged file by file.
        extraBuildCommands = args.extraBuildCommands + ''
          mkdir -p $out/usr/share/guestos
          ln -s ${mesa-fex-guest}/share/guestos/fex-mesa $out/usr/share/guestos/fex-mesa
        '';
      }
    );

  # The launcher's tools, and lsof, without which the client rejects its
  # own web UI's connections.
  extraPkgs = pkgs: [
    pkgs.gnutar
    pkgs.lsof
    pkgs.procps
    pkgs.util-linux
    pkgs.zstd
  ];

  # Libraries that the client's ARM64 programs link and nixpkgs' Steam does
  # not already provide.
  extraLibraries =
    pkgs:
    let
      # steamui.so links GTK 2, which nixpkgs marks broken ahead of removing it.
      unbreak =
        drv:
        drv.overrideAttrs (old: {
          meta = old.meta // {
            problems = removeAttrs old.meta.problems [ "broken" ];
          };
        });
      # Cross builds of GTK 2 run the build platform's GTK 2 as well.
      gtk2 = unbreak (
        pkgs.gtk2.override (prev: {
          buildPackages = prev.buildPackages // {
            gtk2 = unbreak prev.buildPackages.gtk2;
          };
        })
      );
    in
    with pkgs;
    [
      alsa-lib
      at-spi2-atk
      at-spi2-core
      atk
      cairo
      cups
      dbus
      expat
      fontconfig
      freetype
      gdk-pixbuf
      gtk2
      gtk3
      ibus
      libasyncns
      libglvnd
      libice
      libpulseaudio
      libsm
      libsndfile
      libssh2
      libx11
      libxcb
      libxcomposite
      libxdamage
      libxext
      libxfixes
      libxi
      libxinerama
      libxkbcommon
      libxrandr
      libxrender
      libxscrnsaver
      nspr
      nss
      openal
      pango
      pipewire
      SDL2
    ];
}
