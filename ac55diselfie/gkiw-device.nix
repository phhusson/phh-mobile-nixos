{ pkgs, tarball, deviceName, kver, dtbRelPath }:

let
  kernel = pkgs.stdenvNoCC.mkDerivation (finalAttrs: {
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
      kernelAtLeast = pkgs.lib.versionAtLeast kver;
      kernelOlder = pkgs.lib.versionOlder kver;
      features = {};
      buildDTBs = true;
      configfile = "${finalAttrs.finalPackage}/config";
      config = {
        isEnabled = _: false;
        isYes = _: false;
        isModule = _: false;
        isNo = _: true;
        isSet = _: false;
        isDisabled = _: true;
      };
      override = _: finalAttrs.finalPackage;
    };
  });
  gkiwInstall = pkgs.stdenvNoCC.mkDerivation {
      name = "gkiw-install-${deviceName}";
      sourceRoot = ".";
      src = tarball;
      dontBuild = true;
      installPhase = ''
        mkdir -p $out/bin $out/share/gkiw
        cp gki_world/archos-ac55diselfie/usr/bin/gkiw-install $out/bin/gkiw-install
        chmod +x $out/bin/gkiw-install
        cp gki_world/archos-ac55diselfie/firmware.yaml $out/share/gkiw/firmware.yaml

        cp gki_world/archos-ac55diselfie/usr/bin/rmtfs $out/share/gkiw/rmtfs
        cp gki_world/archos-ac55diselfie/usr/bin/memshare $out/share/gkiw/memshare
	chmod +x $out/share/gkiw/rmtfs $out/share/gkiw/memshare
      '';
    };
in
{
  inherit kernel gkiwInstall;
}
