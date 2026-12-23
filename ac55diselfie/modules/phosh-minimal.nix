{ lib, pkgs, ... }:

{
  services.desktopManager.phosh = {
    enable = lib.mkDefault true;
    user = lib.mkDefault "user";
    group = lib.mkDefault "users";
  };
  # Work around nixpkgs' phosh module omitting pkgs.stevia from systemd.packages,
  # which leaves mobi.phosh.OSK.service uninstalled so the OSK never starts.
  systemd.packages = [ pkgs.stevia ];

  programs.calls.enable = lib.mkDefault true;
  hardware.sensor.iio.enable = lib.mkDefault true;

  # Trim background GNOME services and tmpfs churn for slow SD + limited RAM.
  services.gnome = {
    localsearch.enable = false;
    tinysparql.enable = false;
    rygel.enable = false;
    gnome-remote-desktop.enable = false;
    gnome-user-share.enable = false;
    gnome-online-accounts.enable = false;
    gnome-initial-setup.enable = false;
    gnome-browser-connector.enable = false;
  };
  services.dleyna.enable = false;
  services.colord.enable = false;
  services.hardware.bolt.enable = false;
  services.power-profiles-daemon.enable = false;

  systemd.coredump.enable = false;
  services.journald.settings.Journal = {
    Storage = "volatile";
    RuntimeMaxUse = "32M";
  };
  boot.kernel.sysctl."vm.vfs_cache_pressure" = 50;

  services.openssh.enable = lib.mkDefault true;
  networking.networkmanager.enable = lib.mkDefault true;

  services.orca.enable = false;

  # ~220 MB: stops copying the entire nixpkgs source tree into the image
  nix.registry = lib.mkForce {};
  nix.nixPath = lib.mkForce [];
  nix.channel.enable = false;

  # ~150+ MB: drops gnome-user-docs and manpages
  documentation.enable = false;
  documentation.nixos.enable = false;
  environment.gnome.excludePackages = with pkgs; [
    gnome-user-docs
    yelp
    geary
    gnome-tour
  ];

  environment.systemPackages = with pkgs; [
    evtest
    fastfetch
    gnome-console
    portfolio-filemanager
    epiphany
    gnome-calculator
    gnome-clocks
    gnome-text-editor
    loupe
    megapixels
  ];

  # ~120 MB: drops samba if you don't need SMB mounts in the file manager
  services.gvfs.package = pkgs.gvfs.override { samba = null; };
}
