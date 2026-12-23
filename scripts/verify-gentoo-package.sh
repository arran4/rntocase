#!/usr/bin/env bash
# Exercise the rendered recipe with unmodified release payloads in an isolated Portage installation.
set -euo pipefail
candidate=$(realpath -- "${1:?candidate directory}")
version=${2:?recipe version}
archives=$(realpath -- "${3:?archive directory}")
payload=${4:?release, historical or snapshot}
coverage=${5:?no-doc or both}
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]
[[ "$payload" == release || "$payload" == snapshot || "$payload" == historical ]]
archive_version=${6:-$version}
[[ "$archive_version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]
if [[ "$payload" != historical ]]; then [[ "$archive_version" == "$version" ]]; fi
[[ "$coverage" == no-doc || "$coverage" == both ]]
pkg="rntocase-bin-$version"
recipe="$pkg.ebuild"
checksum=$(sha256sum "$candidate/$recipe" | cut -d' ' -f1)
jq -e --arg tag "v$version" --arg recipe "$recipe" --arg checksum "$checksum" '
  .tag == $tag and .repository == "arran4/rntocase" and
  (.files | map(select(.target == "ebuild")) | length == 1 and .[0].asset == $recipe and
   .[0].path == ("app-misc/rntocase-bin/" + $recipe) and .[0].sha256 == $checksum)' "$candidate/pull-packager-index.json"
bash -n "$candidate/$recipe"
grep -Fx 'KEYWORDS="~amd64 ~arm64"' "$candidate/$recipe"
if grep -Fq '_linux_386.tar.gz' "$candidate/$recipe"; then
  echo "Unexpected Gentoo Linux 386 archive" >&2
  exit 1
fi

work=$(mktemp -d)
container=
cleanup() {
  if [[ -n "$container" ]]; then docker rm -v "$container" >/dev/null || true; fi
  rm -rf "$work"
}
trap cleanup EXIT
mkdir -p "$work/overlay/profiles" "$work/overlay/metadata" "$work/overlay/app-misc/rntocase-bin" "$work/distfiles"
printf '%s\n' rntocase-smoke > "$work/overlay/profiles/repo_name"
printf '%s\n' 8 > "$work/overlay/profiles/eapi"
printf '%s\n' app-misc > "$work/overlay/profiles/categories"
printf '%s\n' 'masters = gentoo' 'thin-manifests = true' 'manifest-hashes = BLAKE2B SHA512' 'manifest-required-hashes = BLAKE2B SHA512' > "$work/overlay/metadata/layout.conf"
cp "$candidate/$recipe" "$work/overlay/app-misc/rntocase-bin/"

shopt -s nullglob
for arch in amd64 arm64; do
  name="rntocase_${version}_linux_${arch}.tar.gz"
  if [[ "$payload" == snapshot ]]; then
    inputs=("$archives"/rntocase_*_linux_"$arch".tar.gz)
    [[ ${#inputs[@]} == 1 ]]
    input=${inputs[0]}
  else
    input="$archives/rntocase_${archive_version}_linux_${arch}.tar.gz"
  fi
  [[ -s "$input" ]]
  (cd "$archives"; awk -v file="$(basename "$input")" '$2 == file {print}' checksums.txt > "$work/checksum"; test "$(wc -l < "$work/checksum")" -eq 1; sha256sum --check "$work/checksum")
  inventory=$(tar -tzf "$input")
  grep -Fxq 'rntocase' <<< "$inventory"
  if [[ "$coverage" == no-doc ]] && grep -Fxq rnacronym <<< "$inventory"; then
    echo "Historical regression archive unexpectedly contains rnacronym" >&2
    exit 1
  fi
  if [[ "$coverage" == both ]]; then grep -Fxq LICENSE <<< "$inventory"; fi
  tar -xOzf "$input" rntocase > "$work/dispatcher"
  case "$arch" in
    amd64) readelf -h "$work/dispatcher" | grep -F 'Advanced Micro Devices X86-64' ;;
    arm64) readelf -h "$work/dispatcher" | grep -F 'AArch64' ;;
  esac
  grep -F "$name" "$candidate/$recipe"
  # Historical and snapshot payloads are renamed only inside this disposable fixture.
  # Stable releases use the exact versioned asset names in the verified recipe.
  cp "$input" "$work/distfiles/$pkg-$name"
done

stage3=gentoo/stage3@sha256:b49a69efcf22e141a2cc5e6a08fe75d651463d8ecec0ec055c2da4b97056ec89
portage=gentoo/portage@sha256:ba123797c5c0f8b5c3de0af4cddbaf5878e9d277161dbdb45e740c7d449f7058
container=$(docker create -v /var/db/repos/gentoo "$portage" /bin/true)
docker run --rm --network none --volumes-from "$container:ro" \
  --mount "type=bind,src=$work/overlay,dst=/candidate-overlay,readonly" \
  --mount "type=bind,src=$work/distfiles,dst=/candidate-distfiles,readonly" \
  "$stage3" /bin/bash -euc '
    pkg=$1
    coverage=$2
    mkdir -p /etc/portage/repos.conf /etc/portage/package.accept_keywords /etc/portage/package.use
    printf "%s\n" "[gentoo]" "location = /var/db/repos/gentoo" "auto-sync = no" > /etc/portage/repos.conf/gentoo.conf
    printf "%s\n" "[rntocase-smoke]" "location = /var/db/repos/smoke" "masters = gentoo" "auto-sync = no" > /etc/portage/repos.conf/smoke.conf
    printf "%s\n" "app-misc/rntocase-bin ~amd64" > /etc/portage/package.accept_keywords/rntocase
    mkdir -p /var/db/repos/smoke /var/cache/distfiles
    cp -R /candidate-overlay/. /var/db/repos/smoke/
    cp -R /candidate-distfiles/. /var/cache/distfiles/
    chown -R portage:portage /var/cache/distfiles /var/db/repos/smoke/app-misc/rntocase-bin
    ebuild "/var/db/repos/smoke/app-misc/rntocase-bin/$pkg.ebuild" manifest
    flags=(-doc)
    if [[ "$coverage" == both ]]; then flags+=(doc); fi
    for flag in "${flags[@]}"; do
      printf "%s\n" "app-misc/rntocase-bin $flag" > /etc/portage/package.use/rntocase
      emerge --color=n --ask=n --oneshot --newuse "=app-misc/$pkg::rntocase-smoke"
      test -x /usr/bin/rntocase
      for command in rnacronym:acronym rnreverse:reverse rntocamel:camel rntodarwin:darwin rntodelimited:delimited rntokebab:kebab rntolower:lower rntolowerleading:lowerleading rntopascal:pascal rntosnake:snake rntotitle:title rntoupper:upper rntoupperleading:upperleading rntrim:trim; do
        name=${command%:*}
        subcommand=${command#*:}
        test -x "/usr/bin/$name"
        "/usr/bin/$name" --help > /tmp/wrapper-help 2>&1
        /usr/bin/rntocase "$subcommand" --help > /tmp/dispatcher-help 2>&1
        cmp /tmp/wrapper-help /tmp/dispatcher-help
        test -s /tmp/wrapper-help
        compgen -G "/usr/share/man/man1/rntocase-$subcommand.1*" >/dev/null
      done
      doc="/usr/share/doc/$pkg/LICENSE"
      if [[ "$flag" == doc ]]; then
        grep -qw doc "/var/db/pkg/app-misc/$pkg/USE"
        compgen -G "$doc*" >/dev/null
      else
        if grep -qw doc "/var/db/pkg/app-misc/$pkg/USE" || compgen -G "$doc*" >/dev/null; then
          echo "USE=-doc installed the gated documentation or enabled doc" >&2
          exit 1
        fi
      fi
    done
  ' bash "$pkg" "$coverage"
