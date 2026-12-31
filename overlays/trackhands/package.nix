# TrackHands - Tauri 2 tray app that detects fingers-near-mouth with MediaPipe
# and shows a warning overlay. Packaged nixpkgs-style (pkgs/by-name shape with
# cargo-tauri.hook) so it can be PR'd upstream as pkgs/by-name/tr/trackhands.
#
# Upstream fetches the MediaPipe wasm runtime + the two landmarker models from
# CDNs at runtime (src/lib/detection/constants.ts); the patch rewires them to
# bundled assets under public/mediapipe so detection works offline and the app
# lives up to its "all processing is local" claim.
{
  cargo-tauri,
  fetchFromGitHub,
  fetchPnpmDeps,
  fetchurl,
  glib-networking,
  gst_all_1,
  lib,
  libayatana-appindicator,
  nodejs,
  openssl,
  pkg-config,
  pnpmConfigHook,
  pnpm_11,
  rustPlatform,
  stdenv,
  webkitgtk_4_1,
  wrapGAppsHook4,
}:
let
  faceLandmarkerModel = fetchurl {
    url = "https://storage.googleapis.com/mediapipe-models/face_landmarker/face_landmarker/float16/1/face_landmarker.task";
    hash = "sha256-ZBhOIpsmMQe8K4BMZiXbE0H/K7cxh0sLzC/mVE4Lyf8=";
  };
  handLandmarkerModel = fetchurl {
    url = "https://storage.googleapis.com/mediapipe-models/hand_landmarker/hand_landmarker/float16/1/hand_landmarker.task";
    hash = "sha256-+8KjAIDDxVcJO13fwzRpgTLrNBBEzO4yLM+LzzYHzeE=";
  };
in
stdenv.mkDerivation (finalAttrs: {
  pname = "trackhands";
  version = "1.0.4";

  src = fetchFromGitHub {
    owner = "cacoos";
    repo = "trackhands";
    tag = "v${finalAttrs.version}";
    hash = "sha256-oaGISxbCNPD6rSqDhJTUuQQtrPbBf5LCQajihxV+vfg=";
  };

  # frontend deps (vite/react build); crate lives in src-tauri/
  pnpmDeps = fetchPnpmDeps {
    inherit (finalAttrs)
      pname
      src
      version
      ;
    pnpm = pnpm_11;
    fetcherVersion = 4;
    hash = "sha256-BKypW0IoVPxnGGboneQaRkhCNjHmsOFDUXOM3r+AyiE=";
  };

  # webkit-permission-grant: WebKitGTK denies unhandled permission requests,
  # which blocked the camera entirely (wry doesn't handle the
  # permission-request signal on Linux yet); mediapipe-cpu-delegate swaps the
  # GPU delegate (webkitgtk WebGL path) for the always-works CPU one, which
  # also unblocks the camera since startCamera() only runs after initModels();
  # diagnostic-banners surfaces init failures in the UI instead of the console
  # (release webviews have no devtools)
  # warning-monitor-fallback: gdk has no primary monitor on Wayland, so the
  # warning window was never created there and show_warning() silently did
  # nothing; falls back to the first available monitor and uses real
  # fullscreen on Wayland (position/always_on_top are ignored there)
  patches = [
    ./webkit-permission-grant.patch
    ./warning-monitor-fallback.patch
    ./mediapipe-cpu-delegate.patch
    ./diagnostic-banners.patch
  ];

  cargoDeps = rustPlatform.fetchCargoVendor {
    inherit (finalAttrs)
      pname
      src
      version
      ;
    # vendor from the patched source so the vendored Cargo.lock matches the
    # patched src-tauri/Cargo.lock (lockfile consistency check); repo-root
    # sourceRoot + cargoRoot puts patchPhase and the lock in the same places
    # as the main build
    patches = [ ./webkit-permission-grant.patch ];
    sourceRoot = "source";
    cargoRoot = "src-tauri";
    hash = "sha256-8hFCt6GxPOLf6FGk1CPQycD9giIiH0VpK5EUz3p5iLs=";
  };

  nativeBuildInputs = [
    cargo-tauri.hook
    nodejs
    pkg-config
    pnpmConfigHook
    pnpm_11
    rustPlatform.cargoSetupHook
    wrapGAppsHook4
  ];

  buildInputs = [
    openssl
  ]
  ++ lib.optionals stdenv.hostPlatform.isLinux [
    glib-networking
    libayatana-appindicator
    webkitgtk_4_1
    gst_all_1.gst-plugins-base
    gst_all_1.gst-plugins-good
    gst_all_1.gst-plugins-bad
  ];

  buildAndTestSubdir = "src-tauri";
  # lockfile lives in src-tauri/ too (cargoSetupPostPatchHook checks it there)
  cargoRoot = "src-tauri";

  # tray support: libappindicator-sys dlopens the library by its bare name
  postPatch = lib.optionalString stdenv.hostPlatform.isLinux ''
    substituteInPlace $cargoDepsCopy/*/libappindicator-sys-*/src/lib.rs \
      --replace "libayatana-appindicator3.so.1" \
        "${libayatana-appindicator}/lib/libayatana-appindicator3.so.1"

    # bundle the detection assets instead of fetching them from CDNs at
    # runtime; relative paths resolve against the app's own origin (vite
    # copies public/ into the dist the tauri webview serves)
    substituteInPlace src/lib/detection/constants.ts \
      --replace-fail \
        "https://storage.googleapis.com/mediapipe-models/face_landmarker/face_landmarker/float16/1/face_landmarker.task" \
        "/mediapipe/face_landmarker.task" \
      --replace-fail \
        "https://storage.googleapis.com/mediapipe-models/hand_landmarker/hand_landmarker/float16/1/hand_landmarker.task" \
        "/mediapipe/hand_landmarker.task" \
      --replace-fail \
        "https://cdn.jsdelivr.net/npm/@mediapipe/tasks-vision@0.10.14/wasm" \
        "/mediapipe/wasm"
  '';

  # runs before the tauri hook's beforeBuildCommand (pnpm build:web), so the
  # assets land in the built frontend
  preBuild = ''
    mkdir -p public/mediapipe
    cp ${faceLandmarkerModel} public/mediapipe/face_landmarker.task
    cp ${handLandmarkerModel} public/mediapipe/hand_landmarker.task
    cp -r node_modules/@mediapipe/tasks-vision/wasm public/mediapipe/wasm
    chmod -R u+w public/mediapipe
  '';

  meta = {
    description = "Detects when your fingers are near your mouth and reminds you to stop";
    homepage = "https://trackhands.com";
    changelog = "https://github.com/cacoos/trackhands/releases/tag/v${finalAttrs.version}";
    license = lib.licenses.mit;
    inherit (cargo-tauri.hook.meta) platforms;
    mainProgram = "trackhands";
  };
})
