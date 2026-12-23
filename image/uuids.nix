# Fixed bootstrap identifiers shared by the image and catalog. No per-install
# ID randomization is added in this first image.
let
  espUuid = "1F5C-5309";
  # Derive the FAT volume ID from the canonical Linux UUID. The explicit
  # mapping avoids relying on builtins.toLower, which is not universally
  # available in supported Nix versions.
  espVolumeId =
    "0x"
    +
      builtins.replaceStrings
        [
          "A"
          "B"
          "C"
          "D"
          "E"
          "F"
          "-"
        ]
        [
          "a"
          "b"
          "c"
          "d"
          "e"
          "f"
          ""
        ]
        espUuid;
in
{
  rootUuid = "a19e2784-eb45-4810-9e2b-480e5cc9d079";
  bootUuid = "8f7cef4d-d20c-4eae-adc7-456619632b8c";
  inherit espUuid espVolumeId;
}
