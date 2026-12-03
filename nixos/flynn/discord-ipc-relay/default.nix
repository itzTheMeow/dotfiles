{
  host,
  pkgs,
  ...
}:
{
  home-manager.importUser = [
    (_: {
      systemd.user.services.discord-ipc-relay = {
        Unit.Description = "Relay Discord IPC socket over tailscale";
        Install.WantedBy = [ "default.target" ];
        serviceConfig = {
          ExecStart = "${pkgs.socat}/bin/socat TCP-LISTEN:${
            toString host.ports."discord-ipc"
          },reuseaddr,fork,bind=${host.ip} UNIX-CONNECT:%t/discord-ipc-0";
          Restart = "on-failure";
          RestartSec = 5;
        };
      };
    })
  ];
}
