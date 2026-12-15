{
  config,
  inputs,
  pkgs,
  xelib,
  ...
}:
let
  app = config.apps.paperless;
  # gotenberg 9 doesnt work with paperless
  # TODO:pr https://github.com/NixOS/nixpkgs/issues/598858
  gotenberg = (import inputs.nixpkgs-2605 { system = pkgs.stdenv.hostPlatform.system; }).gotenberg;
  # The TIKA-4110 fallback (retry non-multipart on a Tika 500 for some
  # documents, eg. certain .odt) is dead code: it catches
  # httpx.HTTPStatusError but tika_client raises its own HttpStatusError,
  # so the raw-PUT retry never runs. Patched locally; TODO:pr once an
  # upstream paperless-ngx issue/PR exists (add link here).
  paperlessPatched = pkgs.paperless-ngx.overrideAttrs (old: {
    patches = (old.patches or [ ]) ++ [ ./tika-retry-500.patch ];
  });
in
{
  apps.paperless = {
    domain = "paperless.xela";
    port = 13003;
    enableProxy = true;

    description = "Document Store";
    icon = "paperless-ngx";
  };

  services.paperless = {
    enable = true;
    package = paperlessPatched;
    address = app.ip;
    inherit (app) domain port;

    database.createLocally = true;
    configureTika = true;
    consumptionDir = "/home/paperless_consume";
    consumptionDirIsPublic = true;

    settings = {
      PAPERLESS_DISABLE_REGULAR_LOGIN = true;
      PAPERLESS_CONSUMER_DELETE_DUPLICATES = true;
      PAPERLESS_OCR_LANGUAGE = "eng";
      PAPERLESS_OCR_USER_ARGS.continue_on_soft_render_error = true;
      PAPERLESS_APPS = "allauth.socialaccount.providers.openid_connect";
    };
    environmentFile = config.sops.templates."paperless.env".path;
  };
  systemd.services.paperless-web.after = [ "tailscale-online.service" ];

  services.gotenberg.package = gotenberg;

  sops.groups.paperless = {
    id = "op://Private/bdrrieifx4gegwpuqcrbjbykq4/OAuth/Client ID";
    secret = "op://Private/bdrrieifx4gegwpuqcrbjbykq4/OAuth/Secret";
  };

  sops.templates."paperless.env".content = xelib.toENVString {
    # escape quotes
    PAPERLESS_SOCIALACCOUNT_PROVIDERS = builtins.replaceStrings [ "\"" ] [ "\\\"" ] (
      builtins.toJSON {
        openid_connect = {
          SCOPE = [
            "openid"
            "profile"
            "email"
          ];
          OAUTH_PKCE_ENABLED = true;
          APPS = [
            {
              provider_id = "pocket-id";
              name = "Pocket ID";
              client_id = config.sops.groupPlaceholders.paperless.id;
              secret = config.sops.groupPlaceholders.paperless.secret;
              settings.server_url = xelib.apps.pocket-id.url;
            }
          ];
        };
      }
    );
  };
}
