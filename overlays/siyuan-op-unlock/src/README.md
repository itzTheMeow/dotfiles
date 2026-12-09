# 1Password unlock (siyuan-op-unlock)

SiYuan plugin that unlocks encrypted notebooks with the 1Password CLI. Adds an
"Unlock with 1Password" button to the unlock dialog, which reads the master
password via `op read <ref>` and calls the kernel's
`/api/notebook/unlockAndOpenNotebook`.

The `op://` item ref is configured in the plugin settings (falls back to the
`SIYUAN_MASTER_PASSWORD_OP` environment variable). The 1Password desktop app
handles the biometric/passphrase approval, so no interactive `op` login is
needed.

This plugin is provisioned declaratively from the dotfiles overlay
`overlays/siyuan-op-unlock` (installed via home-manager into the workspace
`data/plugins` directory). Its enable state is excluded from workspace sync via
`data/.siyuan/syncignore` — see `nixos/_features/siyuan/default.nix`.
