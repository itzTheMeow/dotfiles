{
  python3Packages,
  writers,
}:
# 16:9 YouTube thumbnail -> Jellyfin 2:3 season/show poster (blur-fill).
# The poster font is supplied via THUMB2POSTER_FONT by the feature wrapper
writers.writePython3Bin "thumb-converter" {
  libraries = [ python3Packages.pillow ];
  # treefmt doesn't handle python here; keep the hand-written 80+ char lines
  flakeIgnore = [
    "E501"
    "E265" # the script's own shebang line survives the writer's copy
    "W503" # pep8 endorses breaking before binary operators
  ];
} ./thumb-converter.py
