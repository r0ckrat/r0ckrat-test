#!/data/data/com.termux/files/usr/bin/bash
# Run a command inside Ubuntu with the stack and library folders mounted.
# shellcheck disable=SC1091
. "$(dirname "$0")/lib.sh"
exec proot-distro login "$DISTRO" \
  --bind "$STACK_DIR:/srv/stack" \
  --bind "$LIB_DIR:/srv/library" \
  -- "$@"
