# Native Oh My Pi chat

Orbit opens **Oh My Pi** workspaces in chat on iPhone and iPad. The terminal button at the top switches to the same tmux pane. Tap the speech bubbles in the terminal to return. You can type a draft, switch views to check a command and pick up where you left off. Shell workspaces still open directly in the terminal.

## Set up the Mac once

This version targets an Apple silicon Mac with Homebrew tmux at `/opt/homebrew/bin/tmux`, Node.js 20 or newer in the standard Homebrew or local path, and OMP with extension support. It was tested with Oh My Pi 19.8.15 and Node.js 26. The chat controls are in Russian.

1. Set up [SSH in Orbit](../Docs/SSHTerminal.md) and verify the host key. Use the same account for OMP and the installation.
2. From the root of this checkout on the Mac, run `sh Chat/install.sh`. The installer places [one entry point](orbit-chat.ts) in `~/.omp/agent/extensions` and five modules in `~/.local/lib/orbit-chat`. It leaves SSH keys and OMP settings alone.
3. On the phone, select the computer, **Oh My Pi**, a folder and **Start**. For an existing Orbit workspace, open its terminal when OMP is idle, run `/reload` and return to chat. This reloads all OMP extensions and context sources. OMP may refresh its prompt cache on the next request.

Choose the regular tmux workspace for chat. A native Tern desktop tab uses screen sharing. A conversation picker or a host without the extension can still be used through **Открыть терминал**. If chat cannot connect, check the three host tools, run the installer under the SSH account and use **Подключиться снова**.

## Work in chat

- Scroll up and tap **Ранее** to load more history from the current branch. Replies stream into the same message. Markdown, code, links, file changes and expandable tool results have native views. Copy buttons use a local pasteboard item that expires after two minutes.
- The microphone fills the draft using on-device Russian speech recognition when available. Review the draft and tap send. If local recognition is unavailable, use the keyboard's dictation button under your system settings.
- The photo picker accepts one image per message. Orbit resizes it to at most 2048 pixels on its longest side, re-encodes it as JPEG, and asks before sending. History shows an attachment count. The model must support images.
- During a turn, confirm **В очередь** to send a follow-up. With an empty composer, use the stop button and confirm to cancel the current turn. Stopping a turn does not undo work already done.
- Review the Mac, workspace and full tool prompt before choosing **Разрешить один раз** or **Отклонить**. Host-only checks, interactive questions and plan reviews go through the terminal. Chat cannot grant session-wide permissions.
- If a connection drops before confirmation, check the conversation before sending again. Orbit keeps the unsent draft in memory during a reconnect to the same dialog. Leaving a workspace, changing conversations or closing the app can discard a draft.

## Transport and privacy

The app opens a second SSH channel over the verified connection. The command contains a workspace UUID. Text, images and decisions travel as newline-delimited JSON on standard input. The Mac [relay](connect.mjs) connects to an account-private Unix socket under `~/.orbit-chat`. There is no additional TCP listener, API key or external chat service. This channel is independent of the [watch task key](../WatchTasks/README.md).

The [extension](extension.mjs) checks the Orbit tmux server, workspace name and pane owner before serving the main OMP process. It uses the OMP extension API to read the current branch and send messages. It does not scrape terminal output. OMP's own model, provider, tools, history settings and permissions apply. Text, photos and project data sent to OMP may reach the configured provider. Tool results shown in chat can include sensitive data. Anyone with access to the same Mac account can use its sockets.

Each dialog instance has a new ID. Requests to change state carry a timestamp and a unique ticket. A stop is also bound to the active turn. Tool decisions reference a pending approval in that session. The extension ignores hidden messages, internal reasoning blocks and image payloads when building history. Messages are limited to 32,000 UTF-8 bytes and JPEG files to 2,500,000 bytes. Older pages contain up to 40 entries. Very long replies and tool output are shortened for display.

To disable chat, move `~/.omp/agent/extensions/orbit-chat.ts` outside the extensions directory and reload or close the corresponding OMP sessions. The modules under `~/.local/lib/orbit-chat` can then be removed.

## Verify

From the project root on the Mac, run the protocol tests and the isolated OMP test.

```sh
node --test Chat/protocol.test.mjs
node Chat/live-test.mjs
node Chat/live-test.mjs --upgrade
```

The live test creates a temporary home directory, a separate tmux server and a loopback model fixture. It exercises real OMP streaming, reconnects, approvals, images, cancellation, follow-ups and reload. The upgrade variant starts OMP before installing the extension. Neither run needs provider credentials. [Tools/test.sh](../Tools/test.sh) runs the Xcode suite with synthetic SSH and screen-sharing services.
