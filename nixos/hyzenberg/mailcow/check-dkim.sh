#!/usr/bin/env bash
# Nightly check that the DKIM key published in DNS for every mailcow domain
# matches the key rspamd actually signs with (mailcow stores per-domain keys
# in redis: DKIM_PRIV_KEYS/DKIM_SELECTORS). A key rotated in the mailcow UI
# but not in DNS makes every outbound mail carry a FAILING signature, which
# strict receivers (google et al.) silently junk — no bounce. Alerts via ntfy
# on any drift.
set -uo pipefail

mailcowConf="${MAILCOW_CONF:-/opt/mailcow-dockerized/mailcow.conf}"

problems=()
problem() {
  echo "DKIM MISMATCH: $*" >&2
  problems+=("$*")
}

redisPass="$(grep -E '^REDISPASS=' "${mailcowConf}" | cut -d= -f2- || true)"
[ -n "${redisPass}" ] || {
  echo "DKIM CHECK FAILED: no REDISPASS in ${mailcowConf}" >&2
  exit 1
}
redis() {
  docker exec mailcowdockerized-redis-mailcow-1 redis-cli --no-auth-warning -a "${redisPass}" "$@"
}

# modulus helper: PEM private key on stdin
keyModulus() {
  openssl rsa -noout -modulus 2>/dev/null | cut -d= -f2
}
# modulus helper: base64 (SubjectPublicKeyInfo) on stdin
pubModulus() {
  base64 -d 2>/dev/null | openssl rsa -pubin -inform DER -noout -modulus 2>/dev/null | cut -d= -f2
}

while IFS= read -r domain; do
  [ -n "${domain}" ] || continue

  # selector rspamd signs with for this domain
  selector="$(redis HGET DKIM_SELECTORS "${domain}")"
  if [ -z "${selector}" ]; then
    problem "${domain}: no selector in redis (DKIM_SELECTORS)"
    continue
  fi

  # the key rspamd actually signs with
  signingMod="$(redis HGET DKIM_PRIV_KEYS "dkim.${domain}" | keyModulus)"
  if [ -z "${signingMod}" ]; then
    problem "${domain}: no signing key in redis (DKIM_PRIV_KEYS)"
    continue
  fi

  # the key published in DNS (TXT may be split into multiple quoted strings;
  # `|| true` so a missing record doesn't trip errexit from writeShellApplication)
  dnsB64="$(dig +tcp +short TXT "${selector}._domainkey.${domain}" 2>/dev/null | tr -d '" ' | tr -d '\n' | grep -oE 'p=[A-Za-z0-9+/=]+' | sed 's/^p=//' | tr -d '\n' || true)"
  if [ -z "${dnsB64}" ]; then
    problem "${domain}: no DKIM record at ${selector}._domainkey.${domain} in DNS"
    continue
  fi
  # normalize base64 padding
  pad=$(((4 - ${#dnsB64} % 4) % 4))
  [ "${pad}" -ne 0 ] && dnsB64="${dnsB64}$(printf '%*s' "${pad}" '' | tr ' ' '=')"

  dnsMod="$(printf '%s' "${dnsB64}" | pubModulus)"
  if [ -z "${dnsMod}" ]; then
    problem "${domain}: could not parse DNS DKIM key"
    continue
  fi

  if [ "${dnsMod}" != "${signingMod}" ]; then
    problem "${domain}: DNS key != rspamd signing key (publish the DKIM_PUB_KEYS value for ${domain} in DNS)"
  fi
done < <(redis HKEYS DKIM_PRIV_KEYS | sed 's/^dkim\.//')

if [ "${#problems[@]}" -gt 0 ]; then
  ntfy publish -t "DKIM MISMATCH (${#problems[@]} domain(s))" "$(printf '%s\n' "${problems[@]}")" || true
  exit 1
fi
exit 0
