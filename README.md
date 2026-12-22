# Usage Bar

See your remaining Codex, Claude Code, and GitHub Copilot limits in the macOS menu bar, and get notified when they reset.

<img src="docs/screenshot.png" width="340" alt="Usage Bar showing the remaining limits and reset times for five accounts">

## Install

Requires macOS 14+, Apple's command line tools (`xcode-select --install`), and the tools you want to track, signed in (Copilot uses `gh`).

```sh
git clone https://github.com/reed-nicolas/usage-bar.git
cd usage-bar
mkdir -p ~/.config/usage-bar
cp config.example.json ~/.config/usage-bar/config.json
```

Edit `~/.config/usage-bar/config.json` to list your accounts:

```json
{
  "accounts": [
    { "name": "Codex (Research)", "type": "codex", "home": "~/.codex-research" },
    { "name": "Codex (School)", "type": "codex", "home": "~/.codex-school" },
    { "name": "Claude (Work)", "type": "claude", "home": "~/.claude-work", "show": ["Fable", "Week"] },
    { "name": "Claude (Personal)", "type": "claude", "home": "~/.claude-personal" },
    { "name": "Copilot", "type": "copilot", "home": "~/.config/gh" }
  ]
}
```

- `name`: any label you like
- `type`: `codex`, `claude`, `copilot`, or `command`
- `home`: the folder that account is signed in from
- `show` (optional): which limits to show, in order, such as `5h`, `Fable`, or `Week`. Leave it out to show them all.

Then build and open it:

```sh
./build.sh
open "Usage Bar.app"
```

Right-click the icon to open it at login or quit.

## Custom providers

To track anything else, use `command` to run your own script. `home` is the folder it runs in.

```json
{ "name": "Other", "type": "command", "home": "~/scripts", "command": "./limits.sh" }
```

The script should print a list of limits. `left` is the percentage remaining, and `resetsAt` is optional.

```json
[{ "label": "Week", "left": 55, "resetsAt": "2027-01-01T00:00:00Z" }]
```

## Uninstall

Right-click the icon, turn off **Open at Login**, and choose **Quit Usage Bar**. Then delete the `usage-bar` folder you cloned and run:

```sh
rm -rf ~/.config/usage-bar ~/Library/Application\ Support/UsageBar
defaults delete local.usage-bar
```
