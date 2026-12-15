#!/usr/bin/env bash
set -euo pipefail

settings=cluster/api-access.auto.tfvars
if [[ -e "$settings" ]]; then
  printf 'Access is already configured in %s. Edit that file to change it.\n' "$settings"
  exit 0
fi

ip=$(curl -4fsS --max-time 10 https://checkip.amazonaws.com)
if [[ ! "$ip" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]]; then
  printf 'The IPv4 lookup returned an invalid response. Configure api_access_cidrs manually.\n' >&2
  exit 1
fi

IFS=. read -r -a octets <<< "$ip"
for octet in "${octets[@]}"; do
  if ((10#$octet > 255)); then
    printf 'The IPv4 lookup returned an invalid response. Configure api_access_cidrs manually.\n' >&2
    exit 1
  fi
done

umask 077
set -o noclobber
printf 'api_access_cidrs = ["%s/32"]\n' "$ip" > "$settings"
printf 'Saved the sandbox API allowlist in %s.\n' "$settings"
