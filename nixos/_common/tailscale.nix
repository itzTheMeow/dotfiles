{ pkgs, ... }:
{
  services.tailscale.enable = true;

  # systemd service to wait for ip assignment
  systemd.services.tailscale-online = {
    description = "Wait for Tailscale IP assignment";
    after = [
      "tailscaled.service"
      "network-online.target"
    ];
    requires = [ "tailscaled.service" ];
    wants = [ "network-online.target" ];
    wantedBy = [ "multi-user.target" ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      TimeoutStartSec = "5min";
      ExecStart = pkgs.writeShellScript "wait-for-tailscale-ip" ''
        until ${pkgs.iproute2}/bin/ip addr show tailscale0 | ${pkgs.gnugrep}/bin/grep -q 100.64.0; do sleep 0.5; done
      '';
    };
  };

  persist.ed.persist.directories = [ "/var/lib/tailscale" ];
}
