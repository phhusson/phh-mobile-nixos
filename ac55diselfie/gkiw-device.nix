{ pkgs, gkiw-builds, deviceName, dtbRelPath }:

let
  inherit (pkgs) lib;

  gkiwMeta = builtins.fromJSON (builtins.readFile "${gkiw-builds}/${deviceName}.json");
  tarball = pkgs.fetchurl {
    url = gkiwMeta.url;
    hash = gkiwMeta.hash;
  };
  kver = gkiwMeta.kver;

  readConfig =
    configfile:
    let
      matchLine =
        line:
        let
          match = builtins.match "(CONFIG_[^=]+)=([ym])" line;
        in
        lib.optional (match != null) {
          name = builtins.elemAt match 0;
          value = builtins.elemAt match 1;
        };
    in
    builtins.listToAttrs (lib.concatMap matchLine (lib.splitString "\n" (builtins.readFile configfile)));

  kernel = pkgs.stdenvNoCC.mkDerivation (finalAttrs:
    let
      configfile = "${finalAttrs.finalPackage}/config";
      parsedConfig = readConfig configfile;
      attrName = attr: "CONFIG_" + attr;
    in {
      pname = "gkiw-kernel-${deviceName}";
      version = kver;
      src = tarball;
      sourceRoot = ".";

      nativeBuildInputs = [ pkgs.kmod ];

      installPhase = ''
        mkdir -p "$out/dtbs/$(dirname "${dtbRelPath}")"
        mkdir -p "$out/lib/modules/${kver}"

        cp 2ndstage/Image.gz "$out/Image.gz"
        cp 2ndstage/Image.gz-config "$out/config"
        cp "2ndstage/dtbs/${dtbRelPath}" "$out/dtbs/${dtbRelPath}"

        if [ -d "gki_world/${deviceName}/lib/modules/${kver}" ]; then
          cp -r "gki_world/${deviceName}/lib/modules/${kver}/." "$out/lib/modules/${kver}/"
        fi

        touch \
          "$out/lib/modules/${kver}/modules.order" \
          "$out/lib/modules/${kver}/modules.builtin" \
          "$out/lib/modules/${kver}/modules.builtin.modinfo"

        depmod -b "$out" "${kver}"
      '';

      passthru = {
        modDirVersion = kver;
        version = kver;
        kernelVersion = kver;
        kernelAtLeast = lib.versionAtLeast kver;
        kernelOlder = lib.versionOlder kver;
        features = {};
        buildDTBs = true;
        inherit configfile;
        config = {
          isSet = attr: builtins.hasAttr (attrName attr) parsedConfig;
          getValue = attr: parsedConfig.${attrName attr} or null;
          isYes = attr: (parsedConfig.${attrName attr} or null) == "y";
          isNo = attr: (parsedConfig.${attrName attr} or null) == "n";
          isModule = attr: (parsedConfig.${attrName attr} or null) == "m";
          isEnabled = attr:
            let v = parsedConfig.${attrName attr} or null;
            in v == "y" || v == "m";
          isDisabled = attr:
            let v = parsedConfig.${attrName attr} or null;
            in v == null || v == "n";
        } // parsedConfig;
        override = _: finalAttrs.finalPackage;
      };
    });

  gkiwInstall = pkgs.stdenvNoCC.mkDerivation {
    name = "gkiw-install-${deviceName}";
    sourceRoot = ".";
    src = tarball;
    dontBuild = true;
    installPhase = ''
      mkdir -p "$out/bin" "$out/share/gkiw"
      cp "gki_world/${deviceName}/usr/bin/gkiw-install" "$out/bin/gkiw-install"
      chmod +x "$out/bin/gkiw-install"
      cp "gki_world/${deviceName}/firmware.yaml" "$out/share/gkiw/firmware.yaml"

      for helper in rmtfs memshare; do
        if [ -f "gki_world/${deviceName}/usr/bin/$helper" ]; then
          cp "gki_world/${deviceName}/usr/bin/$helper" "$out/share/gkiw/$helper"
          chmod +x "$out/share/gkiw/$helper"
        fi
      done
    '';
  };
in
{
  inherit kernel gkiwInstall;
}
