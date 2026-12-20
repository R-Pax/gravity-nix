{
  lib,
  stdenv,
  fetchFromGitHub,
  bash,
  python3,
  util-linux,
  zstd,
  nix-update-script,
}:

stdenv.mkDerivation {
  pname = "steam-gravity-unwrapped";
  version = "1.0.0.85-unstable-2026-12-18";

  src = fetchFromGitHub {
    owner = "GravityLinux";
    repo = "packages";
    rev = "1dffad9b7bd75fe755b2afbd3cd996c2f698b619";
    sparseCheckout = [ "steam" ];
    hash = "sha256-ZK5oxCTT75kb2P2YSzy7T70cmN3R+/ATjRVL2GG16+4=";
  };

  sourceRoot = "source/steam";

  patches = [ ./nixos.patch ];

  postPatch = ''
    substituteInPlace test_launcher.py \
      --replace-fail '#!/usr/bin/python3' '#!${python3.interpreter}'
  '';

  strictDeps = true;

  buildInputs = [
    bash
    python3
  ];

  nativeCheckInputs = [
    python3
    util-linux
    zstd
  ];

  buildPhase = ''
    runHook preBuild

    $CC -Wall -Wextra -Werror -o exec-pages exec-pages.c

    runHook postBuild
  '';

  doCheck = true;

  checkPhase = ''
    runHook preCheck

    python3 test_fetch_client.py
    python3 test_first_run.py
    python3 test_launcher.py

    runHook postCheck
  '';

  installPhase = ''
    runHook preInstall

    install -Dm755 steam -t $out/bin
    install -Dm755 exec-pages steam-launch fetch-client seed-compat -t $out/libexec/steam-gravity
    install -Dm644 first_run.py -t $out/libexec/steam-gravity
    install -Dm644 first-run-policy.json -t $out/share/steam-gravity
    install -Dm644 compatibilitytool.vdf NOTICE.txt -t $out/share/steam-gravity/proton
    install -Dm644 steam.desktop -t $out/share/applications
    install -Dm644 steam.svg -t $out/share/icons/hicolor/scalable/apps
    install -Dm644 README.md PROTON-SOURCE.md *.patch ../LICENSE LICENSE.icon \
      -t $out/share/doc/steam-gravity

    substituteInPlace $out/bin/steam \
      --replace-fail /usr/libexec/steam-gravity $out/libexec/steam-gravity
    substituteInPlace $out/libexec/steam-gravity/{steam-launch,seed-compat} \
      --replace-fail /usr/libexec/steam-gravity $out/libexec/steam-gravity \
      --replace-fail /usr/share/steam-gravity $out/share/steam-gravity

    runHook postInstall
  '';

  passthru.updateScript = nix-update-script { extraArgs = [ "--version=branch" ]; };

  meta = {
    description = "Gravity Linux's launcher for Valve's native ARM64 Steam client";
    longDescription = ''
      The client itself is not included: the first start downloads it from
      Valve, and Proton for Windows games from Gravity Linux, into the
      user's data directory.
    '';
    homepage = "https://github.com/GravityLinux/packages/tree/main/steam";
    license = lib.licenses.mit;
    mainProgram = "steam";
    platforms = [ "aarch64-linux" ];
  };
}
