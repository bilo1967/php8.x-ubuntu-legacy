#!/usr/bin/env bash
# Stage an existing successful core build; never rebuild PHP or PECL here.
set -Eeuo pipefail
: "${REPO:?}" "${RUN_ID:?}" "${TAG:?}" "${BRANCH:?}" "${GH_TOKEN:?}"
mode=${1:-attach}
[[ "$mode" == attach || "$mode" == stage ]] || exit 1
[[ "$RUN_ID" =~ ^[0-9]+$ ]] || { echo 'Invalid run ID'; exit 1; }
if [[ "$TAG" =~ ^v(8\.[0-9]+)\.([0-9]+)-focal\.[0-9]+$ ]]; then
  minor=${BASH_REMATCH[1]}
  version="$minor.${BASH_REMATCH[2]}"
else
  echo "Invalid core release tag: $TAG"; exit 1
fi
case "$minor:$BRANCH" in
  8.3:main|8.4:php84) ;;
  *) echo "Unsupported PHP/branch combination: $minor/$BRANCH"; exit 1 ;;
esac
run=$(gh api "repos/$REPO/actions/runs/$RUN_ID")
jq -e --arg branch "$BRANCH" '
  .status == "completed" and .conclusion == "success" and
  .head_branch == $branch and .path == ".github/workflows/build.yml"
' <<< "$run" > /dev/null
source_sha=$(jq -r .head_sha <<< "$run")
notes="releases/$TAG.md"
test -s "$notes"
if [[ "$mode" == attach ]]; then
  [[ $(gh release view "$TAG" --repo "$REPO" --json isDraft --jq .isDraft) == true ]]

fi
mkdir -p artifacts/core release-assets
[[ -z $(find release-assets -mindepth 1 -print -quit) ]] || { echo 'Staging directory must be empty'; exit 1; }
gh run download "$RUN_ID" --repo "$REPO" --name "php${minor}-ubuntu20.04-amd64" --dir artifacts/core
test -s artifacts/core/SHA256SUMS
test -s artifacts/core/source-files.sha256
(cd artifacts/core && sha256sum -c SHA256SUMS)
shopt -s nullglob
packages=(artifacts/core/*.deb)
(( ${#packages[@]} >= 30 )) || { echo 'Too few core packages'; exit 1; }
# Require manifest coverage for every package, not just checksum validity of listed files.
(cd artifacts/core && sha256sum ./*.deb | LC_ALL=C sort) > artifacts/computed.sha256
LC_ALL=C sort artifacts/core/SHA256SUMS > artifacts/expected.sha256
cmp artifacts/computed.sha256 artifacts/expected.sha256
for required in "php$minor-cli" "php$minor-fpm" "php$minor-common" "php$minor-ldap" "libapache2-mod-php$minor"; do
  matches=(artifacts/core/"$required"_*.deb)
  (( ${#matches[@]} == 1 )) || { echo "Missing/duplicate $required"; exit 1; }
done
declare -A seen=()
staged_packages=0
for file in "${packages[@]}"; do
  package=$(dpkg-deb -f "$file" Package)
  package_version=$(dpkg-deb -f "$file" Version)
  architecture=$(dpkg-deb -f "$file" Architecture)
  [[ "$architecture" == amd64 || "$architecture" == all ]] || exit 1
  [[ ! -v "seen[$package]" ]] || { echo "Duplicate package $package"; exit 1; }
  seen[$package]=1
  # The release ships its own verified shared dependency in place of any build copy.
  if [[ "$package" == php-common ]]; then
    [[ "$architecture" == all ]]
    continue
  fi
  case "$package" in
    php"$minor"|php"$minor"-*|libapache2-mod-php"$minor"|libphp"$minor"-embed|\
    libapache2-mod-php"$minor"-dbgsym|libphp"$minor"-embed-dbgsym) ;;
    *) echo "Unexpected package $package"; exit 1 ;;
  esac
  [[ "$package_version" == "$version-"*+legacy*~ubuntu20.04 ]] || {
    echo "Version $package_version does not match release $TAG"; exit 1;
  }
  # Keep debug symbols in the build artifact after validating their checksums and metadata.
  [[ "$package" == *-dbgsym ]] && continue
  staged_packages=$((staged_packages + 1))
  # GitHub removes '~' from asset names. Normalize before hashing, without changing .deb contents.
  name=${file##*/}
  name=${name//\~/}
  [[ ! -e "release-assets/$name" ]] || { echo "Duplicate filename $name"; exit 1; }
  cp -- "$file" "release-assets/$name"
done
(( staged_packages >= 30 )) || { echo 'Too few core release packages'; exit 1; }
shared_package=$(bash .github/scripts/fetch-php-common.sh release-assets)
shared_version=$(dpkg-deb -f "$shared_package" Version)
common=(artifacts/core/php"$minor"-common_*.deb)
required_version=$(dpkg-deb -f "${common[0]}" Depends | sed -nE 's/.*php-common \(>= ([^)]+)\).*/\1/p')
if [[ -z "$required_version" ]] || ! dpkg --compare-versions "$shared_version" ge "$required_version"; then
  echo "Shared php-common $shared_version does not meet php$minor-common requirement: ${required_version:-unknown}" >&2
  exit 1
fi
staged_packages=$((staged_packages + 1))
cp artifacts/core/source-files.sha256 release-assets/
printf 'Build run: https://github.com/%s/actions/runs/%s\nSource commit: %s\n' "$REPO" "$RUN_ID" "$source_sha" > release-assets/BUILD-ORIGIN.txt
printf 'Shared dependency: php-common %s\nSource: https://packages.sury.org/php/pool/main/p/php-defaults/php-common_108+debsuryorg22.04.1+1_all.deb\n' "$shared_version" >> release-assets/BUILD-ORIGIN.txt
(cd release-assets && sha256sum ./*.deb > SHA256SUMS && sha256sum -c SHA256SUMS)
cp "$notes" artifacts/release-notes.md
printf '\n## Build provenance\n\nPackages: https://github.com/%s/actions/runs/%s (commit `%s`).\n' "$REPO" "$RUN_ID" "$source_sha" >> artifacts/release-notes.md
cp artifacts/release-notes.md release-assets/RELEASE-NOTES.md
if [[ "$mode" == attach ]]; then
  gh release upload "$TAG" release-assets/* --repo "$REPO"
  echo "Attached $staged_packages Debian packages to draft $TAG; draft remains unpublished."
else
  echo "Prepared $TAG with $staged_packages Debian packages for download; no release was created."
fi
