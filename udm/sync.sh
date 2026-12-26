#!/bin/bash
# Installs a Pi image on the UDM Pro. Pis use it from their next reboot.
#   sync.sh                 download the newest GitHub release, if it is new
#   sync.sh pi-image.tar    install a file you copied over
# It only unpacks files. It never runs anything from the image.
set -euo pipefail

dir=${PI_NETBOOT_DIR:-/data/pi-netboot}
# shellcheck source=/dev/null
. "$dir/config"
mkdir -p "$dir/images"
exec 9> "$dir/lock"
flock -n 9 || { echo "Another sync is running."; exit 0; }

new="$dir/images/.new"
rm -rf "$new"
mkdir "$new"
trap 'rm -rf "$new"' EXIT

if [ $# -gt 0 ]; then
  tar=$1
else
  # The "latest" page redirects to the release's own page, which ends in its tag.
  latest=$(curl -fsSI -o /dev/null -w '%{redirect_url}' "https://github.com/$REPO/releases/latest")
  tag=${latest##*/}
  case "$latest" in
    */releases/tag/*) ;;
    *) echo "No release found for $REPO (is the repo still private?)"; exit 1 ;;
  esac
  if [ "$tag" = "$(cat "$dir/last-release" 2>/dev/null)" ]; then
    echo "Already up to date ($tag)."
    exit 0
  fi
  echo "Downloading $tag, about 500 MB."
  tar="$new/pi-image.tar"
  curl -fsSL --retry 3 -o "$tar" "https://github.com/$REPO/releases/download/$tag/pi-image.tar"
fi

mkdir "$new/image"
tar -xf "$tar" -C "$new/image" --no-same-owner id tftp store.squashfs
id=$(cat "$new/image/id")
[[ $id =~ ^[0-9a-f]{12}$ ]] || { echo "Bad image id."; exit 1; }
for want in tftp/cmdline.txt tftp/initrd store.squashfs; do
  [ -s "$new/image/$want" ] || { echo "The image has no $want."; exit 1; }
done

if [ ! -d "$dir/images/$id" ]; then
  mv "$new/image" "$dir/images/$id"
fi
touch "$dir/images/$id"
ln -sfn "images/$id" "$dir/current.new"
mv -T "$dir/current.new" "$dir/current"
[ -z "${tag:-}" ] || echo "$tag" > "$dir/last-release"
echo "Pis now boot image $id."

# Keep three images, for rollback.
# shellcheck disable=SC2012 # the names are hex ids
ls -t "$dir/images" | tail -n +4 | while read -r old; do rm -rf "${dir:?}/images/$old"; done
