{ lib, pkgs, ... }:

{
  services.desktopManager.phosh = {
    enable = lib.mkDefault true;
    user = lib.mkDefault "user";
    group = lib.mkDefault "users";
  };
  services.openssh.enable = lib.mkDefault true;
  networking.networkmanager.enable = lib.mkDefault true;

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
}
