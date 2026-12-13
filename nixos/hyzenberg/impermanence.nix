{ ... }:
{
  persist.ed = {
    lib = {
      directories = [ "var/lib" ];
      compression = 1;
    };
    home.userDirectories = [
      ".local"
    ];
  };
}
