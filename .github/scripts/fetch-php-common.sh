#!/usr/bin/env bash
set -Eeuo pipefail

destination=${1:?Destination directory required}
filename='php-common_108+debsuryorg22.04.1+1_all.deb'
version='2:108+debsuryorg22.04.1+1'
sha256='15d6f3f7117c16b986b35339dd350c98ec5f2712d6d23fe3c8226658e169e798'
url="https://packages.sury.org/php/pool/main/p/php-defaults/$filename"

download=$(mktemp)
trap 'rm -f -- "$download"' EXIT
curl -fsSL --retry 3 "$url" -o "$download"
printf '%s  %s\n' "$sha256" "$download" | sha256sum -c - >&2
[[ $(dpkg-deb -f "$download" Package) == php-common ]]
[[ $(dpkg-deb -f "$download" Version) == "$version" ]]
[[ $(dpkg-deb -f "$download" Architecture) == all ]]

mkdir -p "$destination"
install -m 0644 "$download" "$destination/$filename"
printf '%s\n' "$destination/$filename"
