# Send a task to Oh My Pi from Apple Watch

Build 19 of this fork adds a task composer to the watch app. Pick an Orbit
workspace, dictate a message with the watch keyboard and review it before
sending. The paired iPhone relays the text to the Mac over SSH. The Mac
passes it to the OMP extension through a local Unix socket.

This feature is experimental. The Mac receiver has been tested locally.
Delivery from a physical watch with a locked iPhone still needs verification.

## Set up the Mac

Use a Mac with Remote Login, Node.js 26, Oh My Pi and tmux. The extension
expects tmux at `/opt/homebrew/bin/tmux`. Run these commands from the Orbit
checkout to install the two files. OMP discovers the extension under the
`.ts` filename.

```sh
mkdir -p "$HOME/.local/lib/orbit-watch" "$HOME/.omp/agent/extensions"
install -m 600 WatchTasks/receive.mjs "$HOME/.local/lib/orbit-watch/receive.mjs"
install -m 600 WatchTasks/orbit-watch.mjs "$HOME/.omp/agent/extensions/orbit-watch.ts"
```

## Pair the relay

1. On iPhone, connect to the Mac in Orbit using the local address and SSH
   device key. Verify the SSH host fingerprint. Enable **Status Widgets**
   and **Show on Apple Watch** in Settings.
2. In **Settings → Задания с часов**, select the Mac and authenticate.
   Copy the new public key. This separate identity is available to Orbit
   after the first unlock following a reboot, including while the phone is locked.
3. Add one line to the Mac account's `~/.ssh/authorized_keys`. Replace the
   executable and receiver paths with their absolute paths on this Mac.
   Replace the example key with the entire public key from step 2. Keep
   both the restriction and the forced command.

   ```text
   restrict,command="/opt/homebrew/bin/node /absolute/path/to/receive.mjs" ssh-ed25519 PUBLIC_KEY orbit-watch-omp
   ```

4. Start a new **Oh My Pi** workspace from Orbit on iPhone. Under **Задания
   с часов**, tap **Проверить связь с Mac** and check the session count.
5. On Apple Watch, tap the Mac, then **Задание OMP**. Choose the workspace,
   dictate your text and confirm the destination and message. Keep the iPhone
   reachable from the watch and on a network that can reach the Mac.

The receiver accepts only list and send requests. The SSH command stays fixed
and requests travel over standard input. OMP processes the text with its usual
tool permissions. Only enable this for a trusted phone and watch. To revoke
access, remove the dedicated key line on the Mac and disable the relay in
Orbit on iPhone.

## Check delivery

The watch reports whether the extension accepted the message. If the agent
is busy, try later. If the connection drops, check the conversation before
resending. Acknowledgement does not mean the agent finished the task.

Run `node --test WatchTasks/test.mjs` to check routing, message validation,
replay handling and session changes with a test receiver.
