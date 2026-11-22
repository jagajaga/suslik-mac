# Sourced by scripts/publish.sh and next-version.sh: the gateway the builds are published to, SUSLIK_SERVER (its base
# URL, the one the apps sign in to). Nothing here names a server: the app has no default one (a fresh install asks), and
# the publisher's own comes from outside the repo. CI: the repository variable SUSLIK_SERVER (quick.yml). A Mac: set
# SUSLIK_SERVER=https://your-gateway.example.com in scripts/local.env (untracked, .gitignore) or in the environment.
_local="$(git rev-parse --show-toplevel 2>/dev/null || echo .)/scripts/local.env"
# shellcheck disable=SC1090
[ -z "${SUSLIK_SERVER:-}" ] && [ -f "$_local" ] && . "$_local"
: "${SUSLIK_SERVER:?SUSLIK_SERVER is not set (the gateway to publish to: the environment, or scripts/local.env)}"
SUSLIK_SERVER="${SUSLIK_SERVER%/}"
