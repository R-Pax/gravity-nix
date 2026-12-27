{
  name = "gravity-plasma-setup";
  enableOCR = true;

  nodes.machine = {
    imports = [ ../image/plasma-setup.nix ];
    services = {
      displayManager.sddm.enable = true;
      desktopManager.plasma6.enable = true;
    };
    virtualisation.memorySize = 4096;
  };

  testScript = ''
    machine.wait_for_unit("display-manager.service")

    with subtest("the wizard logs its user in and starts"):
        machine.succeed("grep -qx User=plasma-setup /etc/sddm.conf.d/99-plasma-setup.conf")
        machine.wait_until_succeeds("pgrep -u plasma-setup -f libexec/plasma-setup", timeout=180)
        machine.wait_for_text("(?i)welcome|language", timeout=180)
        machine.screenshot("wizard")

    with subtest("the account helper finds the account tools"):
        machine.succeed("test -x /run/current-system/sw/bin/useradd")
        machine.succeed("test -x /run/current-system/sw/bin/chpasswd")

    with subtest("the flag stops the wizard"):
        machine.succeed("rm -f /etc/sddm.conf.d/99-plasma-setup.conf && touch /etc/plasma-setup-done")
        machine.shutdown()
        machine.start()
        machine.wait_for_unit("display-manager.service")
        machine.succeed("systemctl show -P ConditionResult plasma-setup.service | grep -qx no")
        machine.fail("pgrep -u plasma-setup")
  '';
}
