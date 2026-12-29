<p align="center">
  <img src="Docs/OrbitBanner.png" alt="Orbit. Control your computers from iPhone and iPad. Two dashboards with glass device tiles on blue and sunset backgrounds." width="100%">
</p>

<p align="center">
  <a href="#build-orbit"><strong>Build Orbit</strong></a> &nbsp; · &nbsp;
  <a href="#connect-a-computer">Connect</a> &nbsp; · &nbsp;
  <a href="#oh-my-pi-chat">Oh My Pi chat</a> &nbsp; · &nbsp;
  <a href="Docs/Guide.md">User guide</a>
</p>

**Orbit** is a native iPhone and iPad app for screen sharing, SSH and file transfers with Macs and Linux computers. Save a computer once with both its local address and its Tailscale address. At home, connect over Wi-Fi. Away from home, open the same tile over your tailnet. The Apple Watch companion lets you swipe between recent device readings.

## Pick up where you left off

Start a build on your Mac, check its output on your phone and save the result to Files. If you need to leave a command running, start it in an **SSH workspace**. The process runs in tmux on the host, so you can close Orbit and reattach later.

[![Orbit on iPhone showing Trackpad Only, an interactive SSH session with the system keyboard and an SFTP folder browser](Docs/OrbitTour.png)](Docs/OrbitTour.png)

| In Orbit | What you can do |
| --- | --- |
| [Screen Sharing](Docs/MacControls.md) | Control a desktop by touch or use your phone as a trackpad. Swipe up with three fingers for Mission Control, or tap **⌘** for one-handed shortcuts. |
| [Split workspace](Docs/Workspace.md) | Keep the whole desktop visible while working in a persistent terminal, browsing files or checking activity. Review a screenshot with OMP, run tests and continue a verified workspace on another device. |
| [SSH](Docs/SSHTerminal.md) | Run commands, search previous output and switch between open sessions. The terminal shows the current folder when the shell reports it. |
| [Files](Docs/Files.md) | Browse over SFTP, preview code and move files or folders between the computer and the iOS Files app. |
| [Tern and Oh My Pi](Docs/Guide.md#tern-and-ssh-workspaces) | Open Tern on the Mac or attach to a persistent development workspace over SSH. |
| [Oh My Pi chat](Chat/README.md) | Continue a project conversation, attach files from your phone, switch models, inspect context usage, answer questions, review plans and browse Git changes over SSH. The terminal remains one tap away. |
| [Connections](Docs/DashboardFolders.md) | Group Macs, servers and inference machines into folders. Choose a device icon, change the grid size and see which services respond. |
| [Status widgets](Monitoring/README.md) | Pick a computer or folder for each widget. See recent CPU, memory and disk use, then open live readings over SSH. An optional private collector receives changes from each machine. |
| [iPad and Apple Watch](Monitoring/README.md#ipad-and-apple-watch) | Compare machines in the iPad Activity sidebar or swipe through them on your paired Apple Watch. |
| [Watch tasks for OMP](WatchTasks/README.md) | In this fork, choose a running Oh My Pi workspace, dictate a task on Apple Watch and review it before sending. Experimental. |
| [Tailscale](Docs/Tailscale.md) | Import devices visible to a connected computer or use read-only API access. Choose which route Orbit tries first. |

## Oh My Pi chat

Why does an 8.42 km trail show up as 8,420 km? In this example, you attach `trail.csv` from Files and ask Oh My Pi to fix the units. Tap the ring to check token usage or open the Git diff to review the Swift changes.

[![Orbit on iPhone showing an Oh My Pi chat with trail.csv attached, context usage at 42% and the Git diff for Trail.swift](Docs/OrbitChat.png)](Docs/OrbitChat.png)

[Set up Oh My Pi chat on your Mac](Chat/README.md#set-up-the-mac-once)

## Build Orbit

You need a Mac with Xcode, Git and Python 3. Orbit targets iOS and iPadOS 18 or later and was tested with Xcode 27.3. Run these commands from the root of your checkout.

```sh
python3 Tools/setup.py
open Orbit.xcodeproj
```

Setup restores the [pinned VNC package](Packages/rootshell-vnc/UPSTREAM), applies [Orbit's changes](Packages/rootshell-vnc/Orbit.patch) and renders missing [device illustrations](Art/Illustrations) locally. It preserves existing artwork.

The project pins [SwiftTerm 1.99.6](https://github.com/migueldeicaza/SwiftTerm/releases/tag/v1.99.6). If Xcode asks about `SwiftTermBuildInfoPlugin`, review it before enabling it. It generates the terminal’s build information and terminfo table.

Select **Orbit** in Xcode for iPhone or iPad, or **OrbitWatch** for a paired Watch simulator. Install the watchOS SDK for the embedded companion, which targets watchOS 11 or later. For a physical device, choose your development team for **Orbit**, **OrbitWidget** and **OrbitWatch**. If you change the app bundle identifier, update the widget and watch identifiers, the Watch companion identifier and the shared widget Keychain group together.

## Connect a computer

1. On a Mac, enable **Remote Login** in **System Settings → General → Sharing**. For desktop control, also enable **Screen Sharing**. On Linux, make sure your account has SSH access.
2. In Orbit, tap **Add a Computer** or **+ → New Connection**. Under **System**, choose **macOS** or **Linux**. Enter your username and a local or Tailscale address, then tap **Save**.
3. Tap the computer and choose **SSH** or **Files**. Compare the first SSH fingerprint with the one on the host before accepting it. The [setup guide](Docs/Guide.md#ssh-terminal) shows how to check it.

Linux profiles start with Screen Sharing off. You can enable VNC over SSH or use [Device Tools](Docs/Tailscale.md#set-up-a-spark) to set up a private desktop on supported Debian and Ubuntu hosts.

### Connections and privacy

Orbit connects directly to your computers. Screen Sharing uses an SSH tunnel by default. If an address is unreachable, automatic routing can try the other address. A rejected login or a changed SSH host key stops the attempt.

Saving credentials is optional. Orbit stores saved logins and device keys in the device's Keychain. Profile exports include usernames and addresses, so keep them private. They exclude passwords, SSH keys and saved host trust.

### Project notes

The screenshots use simulator sessions and sample computers. The Oh My Pi walkthrough uses a demo build with English labels. The current app uses Russian labels for chat controls.

[Artwork preparation](Tools/prepare-icons.sh) uses icons available on the build Mac. Review artwork permissions before distributing a compiled app.

[Keyboard shortcuts](Docs/Keyboard.md) · [Test instructions](Docs/Guide.md#development) · [HarborBridge](Packages/HarborBridge/README.md) · [Third-party notices](Orbit/Acknowledgments.txt)

## License

Orbit is free under the [MIT License](LICENSE). You can build it for your own devices, use it at work, keep a private copy, change bundle identifiers or dependencies, and remove the widget or Watch app. You can also distribute or sell your version. Include the copyright and permission notices in copies or substantial portions of the software.

[Third-party software](Orbit/Acknowledgments.txt) and artwork supplied by others retain their own terms.
