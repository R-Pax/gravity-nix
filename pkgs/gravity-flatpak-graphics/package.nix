{
  lib,
  stdenvNoCC,
  fetchurl,
  rpmextract,
  mesa-gravity,
}:

let
  rev = "997e7ee7894983cdfb109f0d024f4940d0f5fd2f";
in
assert lib.assertMsg (
  mesa-gravity.src.rev == rev
) "gravity-flatpak-graphics is built from mesa-gravity's source and has to be updated with it";

stdenvNoCC.mkDerivation {
  pname = "gravity-flatpak-graphics";
  inherit (mesa-gravity) version;

  # Gravity Linux builds these trees against the freedesktop SDK, for the
  # libraries of the Flatpak runtimes they are used in.
  src = fetchurl {
    name = "gravity-flatpak-graphics.rpm";
    url = "https://download.copr.fedorainfracloud.org/results/adevwithanidea/gravity/fedora-44-aarch64/11482370-mesa/gravity-flatpak-graphics-26.3.0~devel-115.gravity.fc44.aarch64.rpm";
    hash = "sha256-pmEXO1Zv1+MVbyhLN1OsgOy3kT1UwsXBx1Y9zjWDI2o=";
  };

  nativeBuildInputs = [ rpmextract ];

  unpackPhase = ''
    runHook preUnpack
    rpmextract $src
    runHook postUnpack
  '';

  installPhase = ''
    runHook preInstall

    mkdir -p $out/share/flatpak $out/share/doc
    cp -a var/lib/flatpak/extension $out/share/flatpak/
    cp -a usr/share/licenses/gravity-flatpak-graphics $out/share/doc/

    runHook postInstall
  '';

  # Used as they are inside the Flatpak runtimes.
  dontFixup = true;

  passthru.extensions = [
    "org.fedoraproject.Platform.GL.host/aarch64/f45"
    "org.freedesktop.Platform.GL.host/aarch64/25.08"
    "org.freedesktop.Platform.GL.host/aarch64/26.08"
  ];

  meta = {
    description = "Gravity Linux's Mesa for Flatpak applications";
    homepage = "https://github.com/GravityLinux/packages/tree/main/gravity-flatpak-graphics";
    license = with lib.licenses; [
      mit
      bsd3
      sgi-b-20
      asl20
      llvm-exception
    ];
    sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
    platforms = [ "aarch64-linux" ];
  };
}
