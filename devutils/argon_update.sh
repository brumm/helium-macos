#!/bin/zsh
# Merges the latest Helium release into main, builds a release in a separate
# worktree, installs it as /Applications/Argon.app and pushes main to the fork.
#
# Usage: devutils/argon_update.sh [--no-build] [--no-install] [--no-push]
set -euo pipefail

_root_dir=${0:A:h:h}
_main_repo=$_root_dir/helium-chromium
_release_dir=${ARGON_RELEASE_DIR:-${_root_dir}.wt/release}
_app=/Applications/Argon.app
_build=true _install=true _push=true
for _arg in "$@"; do
  case $_arg in
    --no-build) _build=false _install=false ;;
    --no-install) _install=false ;;
    --no-push) _push=false ;;
    *) echo "unknown option: $_arg" >&2; exit 2 ;;
  esac
done

step() { print -P "%B==> $*%b" }
fail() { echo "error: $*" >&2; exit 1 }

cd $_root_dir
[ "$(git branch --show-current)" = main ] || fail "helium-macos is not on main"
[ "$(git -C $_main_repo branch --show-current)" = main ] || fail "helium-chromium is not on main"

step "Fetching upstream"
git fetch -q origin
git -C $_main_repo fetch -q origin

_merged=false
if git merge-base --is-ancestor origin/main main; then
  echo "already up to date with $(git log -1 --format=%s origin/main)"
else
  _merged=true
  _old_chromium=$(cat $_main_repo/chromium_version.txt)
  _target=$(git ls-tree origin/main helium-chromium | awk '{print $3}')
  git -C $_main_repo cat-file -e "$_target^{commit}" \
    || git -C $_main_repo fetch -q origin "$_target"

  step "Unmerging patches"
  if [ -d build/src/.pc ]; then
    (cd build/src && source $_root_dir/devutils/set_quilt_vars.sh && quilt pop -a -q) || true
  fi
  [ ! -f patches/series.merged ] || devutils/update_patches.sh unmerge >/dev/null
  [ -z "$(git status --porcelain)" ] || fail "helium-macos has uncommitted changes"
  [ -z "$(git -C $_main_repo status --porcelain)" ] || fail "helium-chromium has uncommitted changes"

  step "Merging $(git log -1 --format=%s origin/main)"
  git -C $_main_repo merge --no-edit -q "$_target" \
    || fail "conflicts in helium-chromium; resolve them, commit, then run this again"
  if ! git merge --no-edit -q origin/main; then
    git update-index --cacheinfo "160000,$(git -C $_main_repo rev-parse HEAD),helium-chromium"
    [ -z "$(git diff --name-only --diff-filter=U)" ] \
      || fail "conflicts in helium-macos; resolve them, commit, then run this again"
    git commit --no-edit -q
  fi
  git add helium-chromium
  git diff --cached --quiet || git commit -q -m "update: helium-chromium with $(git log -1 --format=%s origin/main)"

  step "Re-applying patches to the dev tree"
  devutils/update_patches.sh merge >/dev/null
  if [ -d build/src/.pc ]; then
    if [ "$_old_chromium" = "$(cat $_main_repo/chromium_version.txt)" ]; then
      (cd build/src && source $_root_dir/devutils/set_quilt_vars.sh \
        && python3 $_main_repo/utils/mount.py mount --symlink -p $_root_dir/patches . \
        && quilt push -a -q --refresh) \
        || fail "a patch no longer applies; fix it with quilt in build/src, then run this again"
    else
      echo "new chromium version: the dev tree needs 'he reset && he setup'" >&2
    fi
  fi
fi

if $_build; then
  step "Building in $_release_dir"
  if [ ! -d $_release_dir ]; then
    git worktree add -q --detach $_release_dir main
    git -C $_main_repo worktree add -q --detach $_release_dir/helium-chromium main
    mkdir -p $_release_dir/build
    ln -s $_root_dir/build/download_cache $_release_dir/build/download_cache
  fi
  # build.sh unpacks over build/src, which only works on an empty directory
  rm -rf $_release_dir/build/src
  git -C $_release_dir checkout -q --detach main
  git -C $_release_dir/helium-chromium checkout -q --detach "$(git ls-tree main helium-chromium | awk '{print $3}')"
  _log=$_root_dir/build/release.log
  echo "log: $_log"
  (cd $_release_dir && unset MACOS_CERTIFICATE_NAME EVS_PASSWD SISO_REAPI_ADDRESS && ./build.sh) > $_log 2>&1 \
    || fail "build failed, see $_log"
fi

if $_install; then
  step "Installing $_app"
  _new=${_app:r}.new.app
  rm -rf $_new
  devutils/argon_stamp.sh $_release_dir/build/src/out/Default/Helium.app $_new
  while pgrep -f "$_app/Contents/MacOS/" >/dev/null; do
    echo "quit Argon to finish installing (waiting)"
    sleep 10
  done
  [ ! -e $_app ] || mv $_app ~/.Trash/"Argon $(date +%Y-%m-%d-%H%M%S).app"
  mv $_new $_app
  echo "installed; the previous version is in the Trash"
fi

if $_push; then
  step "Pushing main to fork"
  git -C $_main_repo push -q fork main
  git push -q fork main
fi
