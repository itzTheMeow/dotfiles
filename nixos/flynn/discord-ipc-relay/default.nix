{
  host,
  pkgs,
  ...
}:
let
  port = host.ports."discord-ipc";
in
{
  systemd.user.services.discord-ipc-relay = {
    description = "Relay Discord IPC socket over tailscale";
    wantedBy = [ "default.target" ];
    serviceConfig = {
      ExecStart = "${pkgs.socat}/bin/socat TCP-LISTEN:${toString port},reuseaddr,fork,bind=${host.ip} UNIX-CONNECT:%t/discord-ipc-0";
      Restart = "on-failure";
      RestartSec = 5;
    };
  };
}
