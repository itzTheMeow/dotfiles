# NixOS Global Rules

This agent is running on NixOS. The system uses flake-based configuration.

## NixOS/Flake Preferences

- **When discussing "nix" (package managers, tools, system configuration):** Prefer **flake-based** solutions (e.g., `nix develop`, `nix flake install`, `nix flake show`) over channel-based commands (e.g., `nix-channel`, `nix-env`)

- **System configuration:** All system configuration is stored in `~/.dotfiles` and managed via Nix flakes. This is a declarative, version-controlled system that gets deployed with `nixos-rebuild switch`

- **Package management:** Nixpkgs packages are accessed through flake inputs rather than relying on pre-built channels

## Development Workflow

- Check flake.lock for dependency versions after updates
- Prefer pure Nix expressions over shell scripts when possible
- Use `nix shell` for development environments

- **Always inline issue/PR links** (GitHub or any other host): when referencing an issue, PR, or similar ticket, render it as a markdown link to the actual URL — e.g. `[test/test#1234](https://github.com/test/test/issues/1234)` — instead of writing the bare `owner/repo#123` shorthand as plain text, which isn't clickable.
- You have the GitHub (gh) CLI available. It is logged in and you can use it to explore GitHub links. Only use it for read-only operations. Do NOT ever submit issues/prs/etc with it.

The nix store is at `/nix/store`. Use `nix eval` for configuration checks and `nix fmt` to format Nix code.
