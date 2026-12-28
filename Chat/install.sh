#!/bin/sh
# Install only the chat extension and its private modules in the current account.
set -eu
umask 077
cd "$(dirname "$0")"
PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
export PATH
test -x /opt/homebrew/bin/tmux || { echo "Homebrew tmux is required." >&2; exit 1; }
node -e 'if (Number(process.versions.node.split(".")[0]) < 20) process.exit(1)' || {
    echo "Install Node.js 20 or later on the SSH host." >&2
    exit 1
}
root="$HOME/.local/lib/orbit-chat"
extensions="$HOME/.omp/agent/extensions"
entry="$extensions/orbit-chat.ts"
modules="protocol.mjs transcript.mjs session.mjs extension.mjs connect.mjs project.mjs controls.mjs reviews.mjs status.mjs"
for file in $modules; do node --check "$file"; done
if [ -L "$root" ] || [ -L "$extensions" ] || [ -L "$entry" ]; then
    echo "Unexpected symbolic link in the extension path." >&2
    exit 1
fi
if [ -e "$entry" ] && ! cmp -s orbit-chat.ts "$entry"; then
    echo "Another orbit-chat.ts exists. Review it before installing." >&2
    exit 1
fi
mkdir -p "$root" "$extensions"
for file in $modules; do
    if [ -L "$root/$file" ] || [ -d "$root/$file" ]; then
        echo "Unexpected module path for $file." >&2
        exit 1
    fi
done
for file in $modules; do
    install -m 600 "$file" "$root/$file"
done
install -m 600 orbit-chat.ts "$entry"
printf '%s\n' 'Orbit Chat installed. Start a new Orbit OMP workspace or type /reload in an idle OMP session.'
