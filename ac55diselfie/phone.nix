{ config, pkgs, lib, mobile-nixos, phh-mesa, gkiw-builds, ... }:

let
  deviceName = "archos-ac55diselfie";
  boardDtbName = "msm8937-ac55diselfie";

  gkiwMeta = builtins.fromJSON (builtins.readFile "${gkiw-builds}/${deviceName}.json");
  gkiw = import ./gkiw-device.nix {
    inherit pkgs deviceName;
    tarball = pkgs.fetchurl {
    	url = gkiwMeta.url;
    	hash = gkiwMeta.hash;
    };
    kver = gkiwMeta.kver;
    dtbRelPath = "${boardDtbName}.dtb";
  };

  toplevel = config.system.build.toplevel;

  populateSdboot = pkgs.writeShellScript "populate-gkiw-sdboot" ''
    set -euo pipefail
    src="$1"
    dest="$2/2ndstage"

    mkdir -p "$dest/dtbs/$(dirname "${boardDtbName}")"
    cp -L "$src/kernel" "$dest/Image.gz.new" && mv "$dest/Image.gz.new" "$dest/Image.gz"
    cp -L "$src/initrd" "$dest/initramfs.new" && mv "$dest/initramfs.new" "$dest/initramfs"
    cp -L "$src/dtbs/${boardDtbName}.dtb" "$dest/dtbs/${boardDtbName}.dtb.new" \
      && mv "$dest/dtbs/${boardDtbName}.dtb.new" "$dest/dtbs/${boardDtbName}.dtb"

    init_path="$(readlink -f "$src/init")"
    printf '%s init=%s\n' "$(cat "$src/kernel-params")" "$init_path" > "$dest/cmdline.new"
    mv "$dest/cmdline.new" "$dest/cmdline"
  '';
in
{
  nixpkgs.overlays = [ (import "${mobile-nixos}/overlay/overlay.nix") ];
  boot.kernelPackages = pkgs.linuxPackagesFor gkiw.kernel;
  system.boot.loader.kernelFile = "Image.gz";

  # Built-in kernel drivers -> don't fail looking for desktop .ko modules for initrd
  boot.initrd.includeDefaultModules = false;
  boot.initrd.availableKernelModules = lib.mkForce [];
  boot.initrd.kernelModules = lib.mkForce [];
  boot.initrd.allowMissingModules = true;

  # --- 1. SD Image Build Settings ---
  sdImage = {
    compressImage = false; # Outputs a raw .img ready for dd
    firmwareSize = 256;    # Default 30 MiB is too small for Image + initramfs
    populateFirmwareCommands = ''
      ${populateSdboot} ${toplevel} firmware
    '';
    populateRootCommands = "";
  };

  # --- 2. On-Device Bootloader Updates ---
  boot.loader.grub.enable = false;
  boot.loader.external = {
    enable = true;
    installHook = pkgs.writeShellScript "install-gkiw-sdboot" ''
      ${populateSdboot} "$1" /boot/firmware
      sync
    '';
  };

  # Mount the FAT32 SD partition at /boot/firmware
  fileSystems."/boot/firmware" = {
    device = "/dev/disk/by-label/FIRMWARE";
    fsType = "vfat";
  };

  # --- 3. Kernel & Watchdog (for gkiw_sd_arm_wdt) ---
  # Replace this with your custom mainline kernel package when ready:
  # boot.kernelPackages = pkgs.linuxPackagesFor (pkgs.callPackage ./kernel.nix {});
  boot.kernelParams = [ "console=tty0" "earlycon" ];
  systemd.settings.Manager.RuntimeWatchdogSec = "30s";

  # --- 4. Minimal Usable Mobile Environment ---
  services.desktopManager.phosh = {
    enable = true;
    user = "user";
    group = "users";
  };
  services.openssh.enable = true;
  networking.networkmanager.enable = true;

  users.users.user = {
    isNormalUser = true;
    extraGroups = [ "wheel" "networkmanager" "video" ];
    initialPassword = "changeme";
    openssh.authorizedKeys.keys = [
       "ecdsa-sha2-nistp256 AAAAE2VjZHNhLXNoYTItbmlzdHAyNTYAAAAIbmlzdHAyNTYAAABBBOq9Grlvv2azZ3DwReFQRc7xx11Ts3wce8LwZNySnRWPD3dc7Spp8VpseyhOwp/k67oYEUlVDj5lPaDkrBqvtS8= phh@phh-desktop"
    ];
  };


  systemd.services.usb-gadget-adb = {
    description = "Setup USB FunctionFS Gadget for adbd";
    unitConfig.DefaultDependencies = false;
    wantedBy = lib.mkForce [ "sysinit.target" ];
    before = [ "adbd.service" ];
    path = [ pkgs.kmod pkgs.util-linux pkgs.coreutils ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
    };
    script = ''
      modprobe libcomposite || true

      G=/sys/kernel/config/usb_gadget/g1
      mkdir -p "$G"
      cd "$G"

      echo 0x18d1 > idVendor   # Google
      echo 0x4ee7 > idProduct  # ADB
      echo 0x0100 > bcdDevice
      echo 0x0200 > bcdUSB

      mkdir -p strings/0x409
      SERIAL="0123456789"
      if [ -r /sys/firmware/devicetree/base/serial-number ]; then
        DT_SN=$(tr -d '\0\n' < /sys/firmware/devicetree/base/serial-number)
        [ -n "$DT_SN" ] && SERIAL="$DT_SN"
      fi
      echo "$SERIAL" > strings/0x409/serialnumber
      echo "gki_world"  > strings/0x409/manufacturer
      echo "NixOS Phone" > strings/0x409/product

      mkdir -p configs/c.1/strings/0x409
      echo "ADB" > configs/c.1/strings/0x409/configuration
      echo 250   > configs/c.1/MaxPower

      mkdir -p functions/ffs.adb
      ln -sf functions/ffs.adb configs/c.1/

      mkdir -p /dev/usb-ffs/adb
      mount -t functionfs adb /dev/usb-ffs/adb
    '';
  };

  # 2. Run adbd and bind the UDC once ep0 is ready
  systemd.services.adbd = {
    description = "Android Debug Bridge Daemon";
    after = [ "usb-gadget-adb.service" ];
    unitConfig.DefaultDependencies = false;
    wantedBy = lib.mkForce [ "sysinit.target" ];
    requires = [ "usb-gadget-adb.service" ];
    path = [ pkgs.coreutils ];
    serviceConfig = {
      ExecStart = "${pkgs.adbd}/bin/adbd";
      ExecStartPost = pkgs.writeShellScript "bind-udc" ''
        for _ in $(seq 1 20); do
          [ -e /dev/usb-ffs/adb/ep1 ] && break
          sleep 0.25
        done
        UDC=$(ls /sys/class/udc | head -n1)
        echo "$UDC" > /sys/kernel/config/usb_gadget/g1/UDC
      '';
      Restart = "always";
    };
  };

  systemd.services.gkiw-firmware = {
    description = "Extract device firmware via gkiw-install";
    wantedBy = [ "multi-user.target" ];
    after = [ "local-fs.target" "systemd-udev-settle.service" ];
    unitConfig.ConditionPathExists = "!/lib/firmware/.gkiw-done";
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
    };
    # Add any runtime tools gkiw-install shells out to (mount, losetup, etc.)
    path = with pkgs; [ coreutils util-linux findutils ];
    script = ''
      mkdir -p /lib/firmware
      # Adjust flags to match gkiw-install's CLI (e.g. firmware-only mode + yaml path)
      ${gkiw.gkiwInstall}/bin/gkiw-install firmware --manifest ${gkiw.gkiwInstall}/share/gkiw/firmware.yaml
      touch /lib/firmware/.gkiw-done
    '';
  };

  systemd.services.gkiw-post-boot = {
    description = "Load gkiw firmwares";
    wantedBy = [ "multi-user.target" ];
    after = [ "local-fs.target" "gkiw-firmware.service" ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
    };
    script = ''
	    for rp in /sys/class/remoteproc/remoteproc*; do
		[ "$(cat "$rp/state")" != "running" ] && echo start > "$rp/state"
	    done
	    echo 1d00000.video-codec > /sys/bus/platform/drivers/qcom-venus/bind
	    echo rpmsg_chrdev > /sys/bus/rpmsg/devices/remoteproc2:smd-edge.APPS_FM.-1.-1/driver_override
	    echo remoteproc2:smd-edge.APPS_FM.-1.-1 > /sys/bus/rpmsg/drivers/rpmsg_chrdev/bind
    '';
  };

  systemd.services.gkiw-rmtfs = {
    description = "GKIW rmtfs";
    wantedBy = [ "multi-user.target" ];
    path = [ pkgs.coreutils ];
    serviceConfig = {
      ExecStart = "${gkiw.gkiwInstall}/share/gkiw/rmtfs";
      Restart = "always";
    };
  };

  systemd.services.gkiw-memshare = {
    description = "GKIW memshare";
    wantedBy = [ "multi-user.target" ];
    path = [ pkgs.coreutils ];
    serviceConfig = {
      ExecStart = "${gkiw.gkiwInstall}/share/gkiw/memshare";
      Restart = "always";
    };
  };

  # ~880 MB: gki_world handles device firmware
  hardware.enableRedistributableFirmware = lib.mkForce false;
  hardware.firmware = lib.mkForce [];

  services.orca.enable = false;

  # ~220 MB: stops copying the entire nixpkgs source tree into the image
  nix.registry = lib.mkForce {};
  nix.nixPath = lib.mkForce [];
  nix.channel.enable = false;

  # ~150+ MB: drops gnome-user-docs, manpages, and one of the webkitgtk copies
  documentation.enable = false;
  documentation.nixos.enable = false;
  environment.gnome.excludePackages = with pkgs; [
    gnome-user-docs
    yelp
    epiphany
    geary
    gnome-tour
  ];

  environment.systemPackages = with pkgs; [
    evtest
    fastfetch
  ];

  # ~120 MB: drops samba if you don't need SMB mounts in the file manager
  services.gvfs.package = pkgs.gvfs.override { samba = null; };

  hardware.graphics = {
    enable = true;
    package = (pkgs.mesa.override {
      galliumDrivers = [ "freedreno" "zink" ];
      vulkanDrivers = [ "freedreno" ]; # Turnip
      vulkanLayers = [];
    }).overrideAttrs (old: {
      version = "phh-${phh-mesa.shortRev or "dirty"}";
      src = phh-mesa;
      # Drop nixpkgs patches if they conflict with your fork
      #patches = [];
      # Bonus: without llvmpipe/radeonsi, you don't need LLVM (~560 MB saved)
      mesonFlags =
        (lib.filter (f:
          !(lib.hasPrefix "-Damdgpu-virtio=" f)
          && !(lib.hasPrefix "-Dllvm=" f)
          && !(lib.hasPrefix "-Dtools=" f)
        ) (old.mesonFlags or []))
        ++ [ "-Dllvm=enabled" "-Dtools=" ];
    });
  };

  sdImage.expandOnBoot = false;

  fileSystems = {
    "/" = lib.mkForce {
      device = "none";
      fsType = "tmpfs";
      options = [ "defaults" "size=50%" "mode=755" ];
    };

    "/mnt/ro-root" = {
      device = "/dev/disk/by-label/NIXOS_SD";
      fsType = "ext4";
      options = [ "ro" ];
      neededForBoot = true;
    };

    "/nix/store" = {
      device = "/mnt/ro-root/nix/store";
      fsType = "none";
      options = [ "bind" "ro" ];
      neededForBoot = true;
    };
  };

  system.stateVersion = "25.05";
}
