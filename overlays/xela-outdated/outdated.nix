# stage 2: looks up the version columns for every tracked attr and assembles
# the final rows - run with:
#   nix eval --impure --json --expr \
#     'import ./outdated.nix { dir = "/path/to/flake"; data = "/path/merged.json"; }'
# data: { system, hosts, entries = [{ host, name, attr, source, version }] }
{
  data,
  dir,
  # pass nextSrc to get the NEXT column: a tarball URL (the next release
  # branch, resolved by the wrapper script) or "unstable" (fallback until the
  # next branch is cut). leave it off to skip that column entirely.
  nextSrc ? null,
}:
let
  inherit (f.inputs.nixpkgs) lib;
  f = builtins.getFlake dir;
  # group entries across hosts: attr -> { name, live = [{ host version source }] }
  grouped = lib.foldl' (
    acc: e:
    let
      cur =
        acc.${e.attr} or {
          name = e.name;
          live = [ ];
        };
    in
    acc
    // {
      ${e.attr} = cur // {
        live = cur.live ++ [
          {
            inherit (e) host source version;
          }
        ];
      };
    }
  ) { } json.entries;
  # meta.homepage of `<pkgs>'.<attr>`, null when missing/unresolvable or not
  # an absolute URL (scheme-less values would resolve as file:// links)
  homepageOf =
    pkgs': attr:
    let
      r = builtins.tryEval (
        let
          v = selectAttr pkgs' attr;
        in
        if !(lib.isDerivation v) then
          null
        else if v ? meta.homepage && lib.isString v.meta.homepage && lib.hasInfix "://" v.meta.homepage then
          v.meta.homepage
        else
          null
      );
    in
    if r.success then r.value else null;
  json = builtins.fromJSON (builtins.readFile data);
  lock = builtins.fromJSON (builtins.readFile (dir + "/flake.lock"));
  mkPkgs =
    input:
    import input.outPath {
      inherit system;
      config.allowUnfree = true;
    };
  # the release *after* the current stable: release-26.05 -> release-26.11,
  # release-26.11 -> release-27.05; null when the ref is not a release branch
  nextRef =
    let
      m = builtins.match "release-([0-9]{2})\\.([0-9]{2})" stableRef;
      mm = if m == null then "" else builtins.elemAt m 1;
      nextYy =
        if m == null then "" else (if (lib.toInt yy) < 9 then "0" else "") + toString ((lib.toInt yy) + 1);
      yy = if m == null then "" else builtins.elemAt m 0;
    in
    if m == null then
      null
    else if mm == "05" then
      "release-${yy}.11"
    else if mm == "11" then
      "release-${nextYy}.05"
    else
      null;
  nextSource =
    if nextSrc == null then
      null
    else if nextSrc == "unstable" then
      unstableRef
    else
      "branch";
  rootInputs = lock.nodes.${lock.root}.inputs;
  rows = map (
    attr:
    let
      # one branch per package: unstable only when explicitly pinned from
      # pkgs.unstable (on any host), stable otherwise
      branch =
        if lib.any (l: l.source == "unstable") t.live then
          "unstable"
        else if lib.any (l: l.source == "stable") t.live then
          "stable"
        else
          "other";
      liveVer = (builtins.head t.live).version;
      # NEXT (only when nextSrc is passed): version in the next release /
      # release preview. Unstable pins show n/a while the next branch is not
      # cut - the fallback instance is the unstable tip, which their TIP
      # column already shows.
      next =
        if nextSrc == null then
          null
        else if nextSrc == "unstable" && branch == "unstable" then
          null
        else
          verOf tipNext attr;
      nextChanged = ours != null && next != null && lib.versionOlder ours next;
      ours =
        if branch != "other" then
          verOf oursPkgs attr
        else if liveVer != null then
          liveVer
        else
          # overridden/wrapped instances without a version string fall back
          # to the locked channel version
          verOf stablePkgs attr;
      oursPkgs = if branch == "unstable" then unstablePkgs else stablePkgs;
      outdated = ours != null && tip != null && lib.versionOlder ours tip;
      t = grouped.${attr};
      tip =
        if branch == "unstable" then
          verUnstable
        else if branch == "stable" then
          verStable
        else
        # "other" instances (outPath differs from the channel package)
        # still get a TIP when the attr resolves upstream - stable tip
        # first, unstable fallback
        if verStable != null then
          verStable
        else
          verUnstable;
      # meta.homepage for the PACKAGE link column: the row's own instance
      # first, unstable as fallback for attrs that don't resolve there
      # (foreign pins, renames)
      url =
        let
          u = homepageOf oursPkgs attr;
        in
        if u == null then homepageOf unstablePkgs attr else u;
      verStable = verOf tipStable attr;
      verUnstable = verOf tipUnstable attr;
    in
    {
      name = t.name;
      inherit
        attr
        branch
        next
        nextChanged
        ours
        outdated
        tip
        url
        ;
      live = map (l: l.host) t.live;
    }
  ) (lib.naturalSort (builtins.attrNames grouped));
  # walk a (possibly dotted) attr path into a scope, null anywhere along it
  selectAttr =
    scope: attr:
    lib.foldl' (s: k: if s == null then null else (s.${k} or null)) scope (lib.splitString "." attr);
  # our locked revisions
  stablePkgs = mkPkgs f.inputs.nixpkgs;
  # follow the root node's input mapping - node names can have _2/_3 suffixes
  stableRef = lock.nodes.${rootInputs.nixpkgs}.original.ref or "nixos-unknown";
  system = json.system;
  # tip for the NEXT column (only when nextSrc is passed): the next release
  # branch tarball when the wrapper resolved one, else the nixos-unstable tip
  # (the closest known preview until the branch is cut). Every package branch
  # compares against this instance.
  tipNext =
    if nextSrc == null then
      null
    else if nextSrc == "unstable" then
      tipUnstable
    else
      import (fetchTarball nextSrc) {
        inherit system;
        config.allowUnfree = true;
      };
  # upstream channel tips (fetched at runtime; cached by fetchTarball)
  tipStable = import (fetchTarball "https://channels.nixos.org/${stableRef}/nixexprs.tar.xz") {
    inherit system;
    config.allowUnfree = true;
  };
  tipUnstable = import (fetchTarball "https://channels.nixos.org/${unstableRef}/nixexprs.tar.xz") {
    inherit system;
    config.allowUnfree = true;
  };
  unstablePkgs = mkPkgs f.inputs.nixpkgs-unstable;
  unstableRef = lock.nodes.${rootInputs."nixpkgs-unstable"}.original.ref or "nixos-unstable";
  # string version of `<pkgs>'.<attr>`, null when missing/unresolvable
  verOf =
    pkgs': attr:
    let
      r = builtins.tryEval (
        let
          v = selectAttr pkgs' attr;
        in
        if !(lib.isDerivation v) then
          null
        else if v ? version && lib.isString v.version then
          v.version
        else
          null
      );
    in
    if r.success then r.value else null;
in
{
  inherit
    nextRef
    nextSource
    stableRef
    unstableRef
    ;
  inherit (json) hosts system;
  packages = rows;
}
