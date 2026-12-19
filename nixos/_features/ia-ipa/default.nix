{
  host,
  pkgs,
  ...
}:
{
  # CLI that uploads .ipa files to archive.org as individual items, with
  # metadata (name/version/bundle id/arch/icon) parsed from the IPA itself
  environment.systemPackages = [ pkgs.xela-ia-ipa ];

  sops.groups.ia_ipa = {
    access = {
      value = "/4i6oijpxkyb7wv27wadiv33hiq/S3 API/Access Key";
      owner = host.username;
      mode = "0400";
    };
    secret = {
      value = "/4i6oijpxkyb7wv27wadiv33hiq/S3 API/Secret Key";
      owner = host.username;
      mode = "0400";
    };
  };

  # repo-own tool, no nixpkgs upstream to compare against
  trackPackages.ignore = [ "xela-ia-ipa" ];
}
