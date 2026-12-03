new modules to check:

- services.matrix-authentication-service.enable
- services.forgejo-runner.instances
- programs.vlc.enable
- programs.xtool.enable

new programs:

- https://codeberg.org/wvhulle/bootvine
- https://docs.ipp.nz/

upgrades:

- https://docs.paperless-ngx.com/migration-v3/
- https://jellyfin.org/posts/jellyfin-release-12.0/

maintenance:

- Postgres users: Following the migration, if you encounter slowdown on Postgres specifically (ie., timing out while loading timelines) you may need to run some manual database maintenance steps. Please check https://docs.gotosocial.org/en/stable/admin/database_maintenance/#postgres.
- fetchPnpmDeps’ fetcherVersion = 1 and fetcherVersion = 2 have been removed, as announced in the 26.05 release. Packages still using them now throw an evaluation error and must migrate to fetcherVersion = 3 (or later) and regenerate their hashes.

simplifications:

- services.nginx has a new option to set the number of worker processes to launch. It’s set by default to auto instead of the previous default 1. Make sure to remove worker_processes from your own config (e.g. services.nginx.appendConfig) as nginx doesn’t allow more than one definition.
- Added virtualisation.oci-containers.containers.<name>.tmpFs to configure tmpfs mounts on OCI containers. Refer to the Docker engine documentation for the full list of mount options.
