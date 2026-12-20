{
  lib,
  stdenv,
  fetchFromGitHub,
  coreutils,
  util-linux,
  fex,
  fex-emu-rootfs-fedora,
  mesa-fex-guest,
  nix-update-script,
}:

stdenv.mkDerivation {
  pname = "gravity-x86";
  version = "0.3.0-unstable-2026-12-18";

  src = fetchFromGitHub {
    owner = "GravityLinux";
    repo = "packages";
    rev = "1dffad9b7bd75fe755b2afbd3cd996c2f698b619";
    sparseCheckout = [ "gravity-x86" ];
    hash = "sha256-WkjgyH9rGjSYMBjlZpPx1JxG224XqzvbYkjO7FtkX1Q=";
  };

  sourceRoot = "source/gravity-x86";

  # FEX reads its global Config.json, where Gravity names the root filesystem,
  # from its own store path. A wrapper would lose the executable binfmt passes.
  patches = [ ./rootfs.patch ];

  # Without 4K pages, or for setuid programs, fex-4k hands the launch to
  # binfmt-dispatcher and muvm, which are not packaged; those launches fail.
  postPatch = ''
    substituteInPlace fex-4k.c \
      --replace-fail /usr/bin/FEXInterpreter ${lib.getExe' fex "FEX"}
    substituteInPlace gravity-x86-rootfs.service \
      --replace-fail "Documentation=file:///usr/share/doc/gravity-x86/README.md" "Documentation=file://$out/share/doc/gravity-x86/README.md" \
      --replace-fail /usr/bin/umount ${lib.getExe' util-linux "umount"} \
      --replace-fail /usr/bin/mount ${lib.getExe' util-linux "mount"} \
      --replace-fail /usr/bin/mkdir ${lib.getExe' coreutils "mkdir"} \
      --replace-fail /usr/share/fex-emu/RootFS/default.erofs ${fex-emu-rootfs-fedora}/share/fex-emu/RootFS/default.erofs \
      --replace-fail /usr/share/gravity-x86/mesa-x86 ${mesa-fex-guest}/share/gravity-x86/mesa-x86
  '';

  strictDeps = true;

  installPhase = ''
    runHook preInstall

    install -Dm755 fex-4k -t $out/libexec/gravity-x86
    install -Dm644 gravity-x86-rootfs.service -t $out/lib/systemd/system
    install -Dm644 README.md LICENSE -t $out/share/doc/gravity-x86

    runHook postInstall
  '';

  passthru.updateScript = nix-update-script { extraArgs = [ "--version=branch" ]; };

  meta = {
    description = "FEX launcher for x86 programs with 4K pages on Gravity Linux kernels";
    homepage = "https://github.com/GravityLinux/packages/tree/main/gravity-x86";
    license = lib.licenses.mit;
    platforms = [ "aarch64-linux" ];
  };
}
