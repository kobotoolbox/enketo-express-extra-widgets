#!/usr/bin/env bash
#
# Interactively build the Enketo Express "extra widgets" image on top of a
# chosen upstream Enketo image, and optionally push it to Docker Hub.
#
# The base image is picked from the release tags of the Enketo repository
# (or `main`). The Dockerfile in the working tree is NOT modified: the FROM
# line is overridden on the fly for this build only.
#
# Defaults can be overridden through the environment:
#   IMAGE=myorg/myimage ./build.sh
#   TAG_LIMIT=30 ./build.sh

set -euo pipefail

ENKETO_REPO="${ENKETO_REPO:-https://github.com/enketo/enketo}"
BASE_IMAGE="${BASE_IMAGE:-ghcr.io/enketo/enketo}"
IMAGE="${IMAGE:-kobotoolbox/enketo-express-extra-widgets}"
TAG_LIMIT="${TAG_LIMIT:-15}"

cd "$(dirname "${BASH_SOURCE[0]}")"

bold() { printf '\033[1m%s\033[0m\n' "$*"; }
info() { printf '\033[36m==>\033[0m %s\n' "$*"; }
err()  { printf '\033[31mERROR:\033[0m %s\n' "$*" >&2; }

confirm() { # confirm "question" [default: y|n]
    local answer default="${2:-n}" hint='[y/N]'
    [[ $default == y ]] && hint='[Y/n]'
    read -r -p "$1 $hint " answer
    answer="${answer:-$default}"
    [[ $answer =~ ^[Yy] ]]
}

command -v docker >/dev/null || { err 'docker is not installed'; exit 1; }
command -v git >/dev/null || { err 'git is not installed'; exit 1; }

# --- 1. Choose the base Enketo version --------------------------------------

info "Fetching release tags from $ENKETO_REPO ..."
# The monorepo also carries legacy per-package tags (enketo-core/x.y.z, ...);
# only the plain x.y.z tags correspond to published Docker images.
# Not `mapfile`: macOS ships bash 3.2, which doesn't have it.
tags=()
while IFS= read -r t; do
    tags+=("$t")
done < <(
    git ls-remote --tags --refs "$ENKETO_REPO" \
        | sed 's|.*refs/tags/||' \
        | grep -E '^[0-9]+\.[0-9]+\.[0-9]+([.-].*)?$' \
        | sort -rV \
        | head -n "$TAG_LIMIT"
)
[[ ${#tags[@]} -gt 0 ]] || err 'Could not fetch any tags; only "main" and manual entry are available'

echo
bold 'Which Enketo version should the image be based on?'
PS3=$'\nEnter a number: '
# The ${tags[@]+...} form avoids an "unbound variable" error on bash < 4.4 when
# the list is empty.
select choice in main ${tags[@]+"${tags[@]}"} 'Other (type a tag)'; do
    case "$choice" in
        '') echo 'Invalid choice, try again.' ;;
        'Other (type a tag)')
            read -r -p 'Base tag: ' base_tag
            [[ -n $base_tag ]] && break
            ;;
        *) base_tag="$choice"; break ;;
    esac
done

base="$BASE_IMAGE:$base_tag"
info "Checking that $base exists ..."
if ! docker manifest inspect "$base" >/dev/null 2>&1; then
    err "Base image $base does not exist or is not accessible"
    exit 1
fi

# --- 2. Choose the name of the image to build -------------------------------

echo
read -r -p "Image name [$IMAGE]: " answer
IMAGE="${answer:-$IMAGE}"

default_tag="$base_tag"
if [[ $base_tag == main ]]; then
    # `main` is a moving target, so stamp the build date on it
    default_tag="main-$(date +%Y%m%d)"
fi
read -r -p "Image tag [$default_tag]: " answer
tag="${answer:-$default_tag}"

build_tags=("$IMAGE:$tag")
if confirm "Also tag as $IMAGE:latest?" n; then
    build_tags+=("$IMAGE:latest")
fi

build_args=()
if confirm 'Build without cache (--no-cache)?' n; then
    build_args+=(--no-cache)
fi
# Always refresh the base image: `main` (and re-published tags) move
build_args+=(--pull)
# Builders using the docker-container driver don't store the result locally
# unless told to, and `docker push` would then fail.
build_args+=(--load)
for t in "${build_tags[@]}"; do
    build_args+=(--tag "$t")
done

# --- 3. Build ---------------------------------------------------------------

echo
bold 'About to build:'
echo "  base image : $base"
for t in "${build_tags[@]}"; do
    echo "  tag        : $t"
done
echo
confirm 'Proceed?' y || { echo 'Aborted.'; exit 0; }

info 'Building ...'
# Override only the first FROM line, feeding the result through stdin so the
# Dockerfile on disk stays untouched. (awk, because the equivalent sed
# expression is GNU-only and fails on macOS.)
awk -v b="$base" '!d && /^FROM /{print "FROM " b; d=1; next} 1' Dockerfile \
    | docker build "${build_args[@]}" --file - .

info 'Build complete:'
for t in "${build_tags[@]}"; do
    echo "  $t"
done

# --- 4. Optionally push -----------------------------------------------------

echo
if ! confirm 'Push to Docker Hub?' n; then
    echo 'Not pushing. Done.'
    exit 0
fi

for t in "${build_tags[@]}"; do
    info "Pushing $t ..."
    if ! docker push "$t"; then
        err "Push of $t failed. If this is an authentication problem, run 'docker login' and then: docker push $t"
        exit 1
    fi
done

info 'Pushed:'
for t in "${build_tags[@]}"; do
    echo "  $t"
done
