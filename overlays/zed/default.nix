final: prev: {
  zed-editor = prev.zed-editor.overrideAttrs (old: {
    # ctrl-enter commits untracked files too when nothing is staged
    patches = (old.patches or [ ]) ++ [ ./commit-untracked.patch ];
  });
}
