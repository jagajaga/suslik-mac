# Sourced by scripts/bundle.sh, publish.sh and next-version.sh: the gateway this repo's builds point at.
# The default is the owner's own deployment (docs/PUBLISHING.md). For your own gateway, set SUSLIK_SERVER to its base
# URL (the one the phone app signs in to): bundle.sh bakes it into the app as the sign-in form's server and the update
# feed (SU_FEED overrides the feed alone).
: "${SUSLIK_SERVER:=https://suslik.example.net/secure/suslik-app}"
