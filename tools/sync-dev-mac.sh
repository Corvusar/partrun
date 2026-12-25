#!/usr/bin/env bash
set -euo pipefail
umask 077

mac=${PARTRUN_MAC:?Set PARTRUN_MAC to the SSH name of your Mac}
repo=$(cd -- "$(dirname -- "$0")/.." && pwd -P)
cd "$repo"
[[ -z "$(git status --porcelain)" ]] || {
    printf 'Commit your changes before syncing the checkout to the Mac.\n' >&2
    exit 1
}

branch=$(git symbolic-ref --short HEAD)
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
printf '%s\n' "$branch" > "$scratch/branch"
git bundle create "$scratch/partrun.bundle" "refs/heads/$branch"

cat > "$scratch/update.sh" <<'EOF'
set -euo pipefail
source_dir=$1
branch=$(cat "$source_dir/branch")
bundle="$source_dir/partrun.bundle"
checkout="$HOME/partrun"
origin=git@github.com:Corvusar/partrun.git

if [[ ! -e "$checkout" && ! -L "$checkout" ]]; then
    git clone --branch "$branch" "$bundle" "$checkout"
    git -C "$checkout" remote set-url origin "$origin"
else
    cd "$checkout"
    [[ ! -L "$checkout" && -d .git && "$(git remote get-url origin)" == "$origin" ]] || {
        printf 'Refusing to update a directory that is not the PartRun checkout.\n' >&2
        exit 1
    }
    [[ "$(git symbolic-ref --short HEAD)" == "$branch" && -z "$(git status --porcelain)" ]] || {
        printf 'PartRun on the Mac needs the same branch and a clean working tree.\n' >&2
        exit 1
    }
    git fetch "$bundle" "refs/heads/$branch"
    git merge-base --is-ancestor HEAD FETCH_HEAD || {
        printf 'The Mac checkout has commits outside the source branch. Resolve them before syncing.\n' >&2
        exit 1
    }
    git merge --ff-only FETCH_HEAD
fi
git -C "$checkout" status --short --branch
git -C "$checkout" log -1 --format='Synced %h %s'
EOF

tar -C "$scratch" -cf - branch partrun.bundle update.sh |
    ssh -T -o BatchMode=yes -o StrictHostKeyChecking=yes "$mac" '
        umask 077
        scratch=$(mktemp -d) || exit 1
        trap '\''rm -rf -- "$scratch"'\'' EXIT
        tar -xf - -C "$scratch" && bash "$scratch/update.sh" "$scratch"
    '
