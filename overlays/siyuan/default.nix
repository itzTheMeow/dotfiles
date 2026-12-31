# Thin overlay on nixpkgs-unstable's siyuan (3.8.2 => 3.9.1, mirroring
# [nixpkgs PR 607257](https://github.com/NixOS/nixpkgs/pull/607257) until it
# merges). Drop the overlay once unstable ships 3.9.1; after that only the
# encrypted-notebook-ocr.patch needs porting onto the native package.
#
# Only changes vs the PR's package (see package.nix header):
#   * kernel gains siyuan-encrypted-notebook-ocr.patch — per-box encrypted-at-
#     rest OCR sidecar, the only custom feature we keep,
#   * tesseract (eng) is wrapped into the desktop app PATH so the kernel's
#     tesseract provider can find it.
final: prev: {
  siyuan = final.unstable.callPackage ./package.nix {
    tesseract = final.unstable.tesseract.override {
      enableLanguages = [ "eng" ];
    };
  };
}
