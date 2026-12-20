{
  lib,
  stdenvNoCC,
  fetchurl,
  rpmextract,
}:

stdenvNoCC.mkDerivation (finalAttrs: {
  pname = "fex-emu-rootfs-fedora";
  version = "44.20260410";

  # Unpacked while fetching, so the store keeps the image but not the RPM.
  src = fetchurl {
    name = "fex-emu-rootfs-fedora-${finalAttrs.version}-unpacked";
    url = "https://kojipkgs.fedoraproject.org/packages/fex-emu-rootfs-fedora/44%5e20260410.n.0/1.fc44/noarch/fex-emu-rootfs-fedora-44%5e20260410.n.0-1.fc44.noarch.rpm";
    downloadToTemp = true;
    recursiveHash = true;
    nativeBuildInputs = [ rpmextract ];
    postFetch = ''
      mkdir -p $out
      cd $out
      rpmextract "$downloadedFile"
    '';
    hash = "sha256-1EimFt2RKH9sSISbZH3MoUqYbx5MxZLxsZu7qnNvhnw=";
  };

  dontUnpack = true;

  installPhase = ''
    runHook preInstall

    mkdir -p $out/share/fex-emu/RootFS $out/share/doc
    ln -s ${finalAttrs.src}/usr/share/fex-emu/RootFS/default.erofs $out/share/fex-emu/RootFS/
    ln -s ${finalAttrs.src}/usr/share/licenses/fex-emu-rootfs-fedora $out/share/doc/

    runHook postInstall
  '';

  meta = {
    description = "Fedora x86 root filesystem image for FEX";
    homepage = "https://src.fedoraproject.org/rpms/fex-emu-rootfs-fedora";
    license = lib.licenses.free;
    sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
    platforms = [ "aarch64-linux" ];
  };
})
