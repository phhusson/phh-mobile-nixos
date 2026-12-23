{ config, lib, pkgs, ... }:

let
  cfg = config.services.adbGadget;

  serialScript =
    if cfg.serialNumber != null then
      ''SERIAL=${lib.escapeShellArg cfg.serialNumber}''
    else
      ''
        SERIAL=""
        if [ -r /sys/firmware/devicetree/base/serial-number ]; then
          SERIAL=$(tr -d '\0\n' < /sys/firmware/devicetree/base/serial-number)
        fi
        if [ -z "$SERIAL" ] && [ -r /etc/machine-id ]; then
          MID=$(tr -d '\0\n' < /etc/machine-id)
          if [ -n "$MID" ] && [ "$MID" != "uninitialized" ]; then
            SERIAL="$MID"
          fi
        fi
        if [ -z "$SERIAL" ] && [ -r /proc/sys/kernel/hostname ]; then
          HN=$(tr -d '\0\n' < /proc/sys/kernel/hostname)
          if [ -n "$HN" ] && [ "$HN" != "(none)" ] && [ "$HN" != "localhost" ]; then
            SERIAL="$HN"
          fi
        fi
        [ -n "$SERIAL" ] || SERIAL="0123456789"
      '';

  bindUdcScript = pkgs.writeShellScript "bind-udc" ''
    G=/sys/kernel/config/usb_gadget/g1
    UDC=""
    for _ in $(seq 1 40); do
      ${
        if cfg.udc != null then
          ''
            CAND=${lib.escapeShellArg cfg.udc}
            [ -e "/sys/class/udc/$CAND" ] && UDC="$CAND"
          ''
        else
          ''UDC=$(ls /sys/class/udc 2>/dev/null | head -n1)''
      }
      if [ -e /dev/usb-ffs/adb/ep1 ] && [ -n "$UDC" ]; then
        break
      fi
      sleep 0.25
    done

    if [ ! -e /dev/usb-ffs/adb/ep1 ] || [ -z "$UDC" ]; then
      echo "adbd: timed out waiting for FunctionFS ep1 or UDC" >&2
      exit 1
    fi

    CUR_UDC=$(cat "$G/UDC" 2>/dev/null || true)
    if [ -n "$CUR_UDC" ]; then
      echo "" > "$G/UDC"
    fi
    echo "$UDC" > "$G/UDC"
  '';
in
{
  options.services.adbGadget = {
    enable = lib.mkEnableOption "early-boot USB FunctionFS ADB gadget and adbd";

    idVendor = lib.mkOption {
      type = lib.types.str;
      default = "0x18d1";
      description = "USB vendor ID for the ADB gadget.";
    };

    idProduct = lib.mkOption {
      type = lib.types.str;
      default = "0x4ee7";
      description = "USB product ID for the ADB gadget.";
    };

    manufacturer = lib.mkOption {
      type = lib.types.str;
      default = "gki_world";
      description = "USB manufacturer string for the ADB gadget.";
    };

    product = lib.mkOption {
      type = lib.types.str;
      default = "NixOS Phone";
      description = "USB product string for the ADB gadget.";
    };

    serialNumber = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = "Explicit USB serial number. When null, falls back through DT serial-number, /etc/machine-id, and hostname.";
    };

    udc = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = "Specific UDC name under /sys/class/udc to bind. When null, uses the first available UDC.";
    };
  };

  config = lib.mkIf cfg.enable {
    systemd.services.usb-gadget-adb = {
      description = "Setup USB FunctionFS Gadget for adbd";
      wantedBy = [ "sysinit.target" "rescue.target" "emergency.target" ];
      requires = [ "sys-kernel-config.mount" ];
      after = [ "sys-kernel-config.mount" ];
      before = [ "adbd.service" "shutdown.target" ];
      conflicts = [ "shutdown.target" ];
      unitConfig.DefaultDependencies = false;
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

        echo ${lib.escapeShellArg cfg.idVendor} > idVendor
        echo ${lib.escapeShellArg cfg.idProduct} > idProduct
        echo 0x0100 > bcdDevice
        echo 0x0200 > bcdUSB

        mkdir -p strings/0x409
        ${serialScript}
        echo "$SERIAL" > strings/0x409/serialnumber
        echo ${lib.escapeShellArg cfg.manufacturer} > strings/0x409/manufacturer
        echo ${lib.escapeShellArg cfg.product} > strings/0x409/product

        mkdir -p configs/c.1/strings/0x409
        echo "ADB" > configs/c.1/strings/0x409/configuration
        echo 250 > configs/c.1/MaxPower

        mkdir -p functions/ffs.adb
        ln -sf functions/ffs.adb configs/c.1/

        mkdir -p /dev/usb-ffs/adb
        mountpoint -q /dev/usb-ffs/adb || mount -t functionfs adb /dev/usb-ffs/adb
      '';
    };

    systemd.services.adbd = {
      description = "Android Debug Bridge Daemon";
      wantedBy = [ "sysinit.target" "rescue.target" "emergency.target" ];
      requires = [ "usb-gadget-adb.service" ];
      after = [ "usb-gadget-adb.service" ];
      before = [ "shutdown.target" ];
      conflicts = [ "shutdown.target" ];
      unitConfig.DefaultDependencies = false;
      path = [ pkgs.coreutils ];
      serviceConfig = {
        ExecStart = "${pkgs.adbd}/bin/adbd";
        ExecStartPost = bindUdcScript;
        Restart = "always";
      };
    };
  };
}
