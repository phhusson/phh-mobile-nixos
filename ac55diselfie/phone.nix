{ config, pkgs, lib, mobile-nixos, phh-mesa, gkiw-builds, ... }:

let
  deviceName = "archos-ac55diselfie";
  boardDtbName = "msm8937-ac55diselfie";

  gkiw = import ./gkiw-device.nix {
    inherit pkgs gkiw-builds deviceName;
    dtbRelPath = "${boardDtbName}.dtb";
  };

  toplevel = config.system.build.toplevel;

  rootPartUuid = "${lib.toLower (lib.removePrefix "0x" config.sdImage.firmwarePartitionID)}-02";

  nixStoreSquashfs = pkgs.stdenvNoCC.mkDerivation {
    name = "nix-store-squashfs.img";
    __structuredAttrs = true;
    unsafeDiscardReferences.out = true;
    nativeBuildInputs = [ pkgs.squashfs-tools ];
    # 128 KiB blocks keep cold random-read latency low with CONFIG_SQUASHFS_DECOMP_SINGLE=y.
    buildCommand = ''
      closureInfo=${pkgs.closureInfo { rootPaths = config.sdImage.storePaths; }}
      SOURCE_DATE_EPOCH=0 mksquashfs $(cat "$closureInfo/store-paths") "$out" \
        -no-hardlinks -keep-as-directory -all-root -b 131072 -comp gzip \
        -processors "$NIX_BUILD_CORES" -root-mode 0755
    '';
  };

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
  imports = [
    ./modules/adb.nix
    ./modules/phosh-minimal.nix
  ];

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
    rootFilesystemImage = nixStoreSquashfs;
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
  boot.kernelParams = [ "console=tty0" "earlycon" ];
  # systemd PID 1 only pets one watchdog device (/dev/watchdog0 by default).
  systemd.settings.Manager.RuntimeWatchdogSec = "30s";

  # Pet /dev/watchdog1 as well (if present) using a tiny libc-only helper.
  services.udev.extraRules = ''
    SUBSYSTEM=="watchdog", KERNEL=="watchdog1", TAG+="systemd", ENV{SYSTEMD_WANTS}+="watchdog1.service"
  '';
  systemd.services.watchdog1 =
    let
      watchdogPet = pkgs.writeCBin "watchdog-pet" ''
        #include <errno.h>
        #include <fcntl.h>
        #include <linux/watchdog.h>
        #include <signal.h>
        #include <stdio.h>
        #include <stdlib.h>
        #include <sys/ioctl.h>
        #include <unistd.h>

        static volatile sig_atomic_t stop = 0;

        static void handle_signal(int sig) {
          (void)sig;
          stop = 1;
        }

        int main(int argc, char **argv) {
          const char *dev = argc > 1 ? argv[1] : "/dev/watchdog1";
          int timeout = argc > 2 ? atoi(argv[2]) : 30;
          int interval = argc > 3 ? atoi(argv[3]) : 5;

          if (timeout <= 0 || interval <= 0) {
            fprintf(stderr, "usage: %s [device] [timeout_sec] [interval_sec]\n", argv[0]);
            return 1;
          }

          struct sigaction sa = { .sa_handler = handle_signal };
          sigemptyset(&sa.sa_mask);
          sigaction(SIGTERM, &sa, NULL);
          sigaction(SIGINT, &sa, NULL);

          int fd = open(dev, O_WRONLY | O_CLOEXEC);
          if (fd < 0) {
            perror(dev);
            return 1;
          }

          if (ioctl(fd, WDIOC_SETTIMEOUT, &timeout) < 0) {
            if (errno != ENOTTY && errno != EOPNOTSUPP && errno != EINVAL) {
              perror("WDIOC_SETTIMEOUT");
            }
          } else if (timeout > 0 && interval >= timeout) {
            interval = timeout > 2 ? timeout / 3 : 1;
          }

          while (!stop) {
            if (ioctl(fd, WDIOC_KEEPALIVE, 0) < 0) {
              if (write(fd, "\0", 1) < 0) {
                perror("keepalive");
                close(fd);
                return 1;
              }
            }
            sleep((unsigned int)interval);
          }

          /* Magic close so watchdogs supporting it disarm on clean shutdown. */
          if (write(fd, "V", 1) < 0) {
            perror("magic close");
          }
          close(fd);
          return 0;
        }
      '';
    in
    {
      description = "Pet /dev/watchdog1";
      unitConfig.DefaultDependencies = false;
      before = [ "shutdown.target" ];
      conflicts = [ "shutdown.target" ];
      serviceConfig = {
        ExecStart = "${watchdogPet}/bin/watchdog-pet /dev/watchdog1 30 5";
        Restart = "always";
        RestartSec = "1s";
      };
    };

  # --- 4. User Account ---
  users.users.user = {
    isNormalUser = true;
    extraGroups = [ "wheel" "networkmanager" "video" ];
    initialPassword = "1111";
    openssh.authorizedKeys.keys = [
      "ecdsa-sha2-nistp256 AAAAE2VjZHNhLXNoYTItbmlzdHAyNTYAAAAIbmlzdHAyNTYAAABBBOq9Grlvv2azZ3DwReFQRc7xx11Ts3wce8LwZNySnRWPD3dc7Spp8VpseyhOwp/k67oYEUlVDj5lPaDkrBqvtS8= phh@phh-desktop"
    ];
  };

  services.adbGadget.enable = true;

  systemd.services.gkiw-firmware = {
    description = "Extract device firmware via gkiw-install";
    wantedBy = [ "multi-user.target" ];
    after = [ "local-fs.target" "systemd-udev-settle.service" ];
    unitConfig.ConditionPathExists = "!/lib/firmware/.gkiw-done";
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
    };
    # Add any runtime tools gkiw-install shells out to (mount, awk, etc.)
    path = with pkgs; [ coreutils util-linux findutils gawk ];
    script = ''
      mkdir -p /lib/firmware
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

  hardware.graphics = {
    enable = true;
    package = (pkgs.mesa.override {
      galliumDrivers = [ "freedreno" "zink" ];
      vulkanDrivers = [ "freedreno" ]; # Turnip
      vulkanLayers = [];
    }).overrideAttrs (old: {
      version = "phh-${phh-mesa.shortRev or "dirty"}";
      src = phh-mesa;
      # Keep LLVM enabled while nixpkgs sets -Dgallium-rusticl=true;
      # disabling LLVM also requires -Dgallium-rusticl=false.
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

    "/nix/store" = {
      device = "/dev/disk/by-partuuid/${rootPartUuid}";
      fsType = "squashfs";
      options = [ "ro" ];
      neededForBoot = true;
    };
  };

  system.stateVersion = "25.05";
}
