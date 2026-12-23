# Fixed bootstrap identifiers shared by the image and catalog. No per-install
# ID randomization is added in this first image.
{
  rootUuid = "a19e2784-eb45-4810-9e2b-480e5cc9d079";
  bootUuid = "8f7cef4d-d20c-4eae-adc7-456619632b8c";

  # newfs_msdos -I 0x1f5c5309; Linux displays the vfat UUID as 1F5C-5309.
  espVolumeId = "0x1f5c5309";
  espUuid = "1F5C-5309";
}
