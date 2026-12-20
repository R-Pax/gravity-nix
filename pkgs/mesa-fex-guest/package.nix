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
) "mesa-fex-guest is built from mesa-gravity's source and has to be updated with it";

stdenvNoCC.mkDerivation {
  pname = "mesa-fex-guest";
  inherit (mesa-gravity) version;

  # Gravity Linux builds these x86 trees in a Fedora x86_64 chroot, against
  # the libraries of the root filesystems they are used with.
  src = fetchurl {
    name = "mesa-fex-guest.rpm";
    url = "https://download.copr.fedorainfracloud.org/results/adevwithanidea/gravity/fedora-44-x86_64/11482371-mesa-fex-guest/mesa-fex-guest-26.3.0~devel-115.gravity.1.fc44.x86_64.rpm";
    hash = "sha256-bGqaxIL4nzmUNdrs2Ql7UHzOYeVa/IV38FRDYWCmfBc=";
  };

  nativeBuildInputs = [ rpmextract ];

  unpackPhase = ''
    runHook preUnpack
    rpmextract $src
    runHook postUnpack
  '';

  installPhase = ''
    runHook preInstall

    mkdir -p $out/share/gravity-x86 $out/share/guestos $out/share/doc
    cp -a usr/lib/mesa-fex-guest/gravity-x86 $out/share/gravity-x86/mesa-x86
    cp -a usr/lib/mesa-fex-guest/guestos $out/share/guestos/fex-mesa
    cp -a usr/share/doc/mesa-fex-guest $out/share/doc/
    cp -a usr/lib/mesa-fex-guest/MANIFEST-*.json usr/share/licenses/mesa-fex-guest/* $out/share/doc/mesa-fex-guest/

    runHook postInstall
  '';

  # x86 binaries, used as they are inside the x86 root filesystems.
  dontFixup = true;

  meta = {
    description = "Gravity Linux's x86 Mesa for x86 programs run through FEX";
    homepage = "https://github.com/GravityLinux/packages/tree/main/mesa-fex-guest";
    license = with lib.licenses; [
      mit
      lgpl21Plus
      gpl3Plus
      gccException31
      gpl2Only
      asl20
      bsd3
      zlib
    ];
    sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
    platforms = [ "aarch64-linux" ];
  };
}
