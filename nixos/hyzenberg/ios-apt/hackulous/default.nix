# Synthetic apt repo for the archived cydia.hackulo.us package set.
#
# The original repo's apt metadata never survived the Wayback Machine
# (Release/Packages were captured as the site's HTML fallback page), but
# every .deb it served did. This module reconstructs the metadata
# (deblist.json + Packages, generated once by scanning the downloaded
# captures with dpkg-deb) and serves a tiny frozen repo tree; the .deb
# requests are redirected per-file to their latest-good Wayback capture
# (pinned timestamps from the CDX index, one entry each in deblist.json).
#
# xela-apt-mirror syncs it like any other repo (see the hackulous entry in
# ../apt-mirror.nix): once the debs are pooled, later syncs never touch the
# Wayback Machine again (ensureDeb short-circuits on checksum-verified
# pool files), so the redirects are only exercised during the first archive.
#
# NOTE: never remove the hackulous repo entry from the mirror config - the
# mirror's sweep deletes the data dir (and orphaned pool files) of any repo
# that leaves the config, which would destroy the archive. The synthetic
# seed itself is cheap to keep (a few KB of metadata).
{
  lib,
  pkgs,
  xelib,
  ...
}:
let
  subdomain = "apt-mirrors";
  # reserved path under the mirror vhost: the mirror serves its own archived
  # copy at /<name>, so the seed metadata lives here to avoid the collision
  seedPath = "/__synthetic_hackulo.us";
  deblist = builtins.fromJSON (builtins.readFile ./deblist.json);

  release = pkgs.writeText "hackulous-Release" ''
    Origin: hackulo.us (archived)
    Label: hackulo.us (archived)
    Suite: stable
    Codename: stable
    Version: 2012
    Date: Sat, 17 Nov 2012 00:00:00 GMT
    Components: main
    Architectures: iphoneos-arm
    Description: Reconstructed apt metadata for the archived cydia.hackulo.us package set; package files redirect to their Wayback Machine captures.
  '';

  seed = pkgs.runCommand "hackulous-synthetic-repo" { } ''
    mkdir -p $out
    cp ${release} $out/Release
    cp ${./Packages} $out/Packages
    ${pkgs.gzip}/bin/gzip -9n -c ${./Packages} > $out/Packages.gz
  '';

  # one nginx map entry per archived deb: request URI -> raw capture URL
  debTargets = map (
    {
      file,
      ts,
      ...
    }:
    "    ${seedPath}/${file} https://web.archive.org/web/${ts}id_/http://cydia.hackulo.us/${file};"
  ) deblist;

  nginxDebMap = lib.concatStringsSep "\n" (
    [
      "map $uri $hackulous_deb_target {"
      "    default \"\";"
    ]
    ++ debTargets
    ++ [
      "}"
    ]
  );
in
{
  # the redirect targets must be resolvable at http level, before vhost
  # location matching
  services.nginx.commonHttpConfig = nginxDebMap + "\n";
  # the seeded deb URIs are too long for the default map hash buckets
  services.nginx.mapHashBucketSize = 128;

  services.nginx.virtualHosts."${subdomain}.${xelib.domain}".locations = {
    # metadata files are served straight from the seed
    "= ${seedPath}/Release".alias = "${seed}/Release";
    "= ${seedPath}/Packages".alias = "${seed}/Packages";
    "= ${seedPath}/Packages.gz".alias = "${seed}/Packages.gz";
    # listed debs redirect to their archived capture; anything else 404s
    "~ ^/__synthetic_hackulo\\.us/[^/]+\\.deb$".extraConfig = ''
      if ($hackulous_deb_target = "") { return 404; }
      return 302 $hackulous_deb_target;
    '';
  };
}
