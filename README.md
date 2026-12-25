# WhatsApp panel for Noctalia

A small, keyboard-driven WhatsApp client for Noctalia v5. 

It runs a local Rust daemon that stays connected to WhatsApp Web, plus a Noctalia panel that lets you browse recent chats and reply without leaving the keyboard. 

  <img src="assets/demo.gif" width="500" alt="WhatsApp Noctalia dropdown demo" />

## Features

- Floating Noctalia panel 
- Recent chats sorted by latest message.
- Vim-style keyboard navigation.
- Reply to the selected chat from the panel.
- Auto-refreshes chats every second while the panel is open.
- Buffers the latest 20 messages per chat in memory.
- Sends desktop notifications for incoming text messages.
- Keeps the WhatsApp session in SQLite, so pairing survives daemon restarts.
- Text-only, localhost-only, no cloud service.

## How it works

```text
   noctalia msg panel-toggle me/whatsapp:chats
    -> whatsapp/panel.luau
      -> HTTP http://127.0.0.1:8080
        -> wa-daemon (Rust + axum)
          -> whatsapp-rust
          -> SQLite session (whatsapp.db)
          -> D-Bus notifications on incoming messages
```

The daemon receives messages through `whatsapp-rust` and updates an in-memory chat store. The panel reads that store over local HTTP. The store is intentionally ephemeral: restarting the daemon clears cached chats, while the SQLite session keeps the WhatsApp login.

## Setup

### 1. Build and install the daemon

```sh
nix build .#wa-daemon
mkdir -p ~/.local/share/wa-daemon
install -m755 result/bin/wa-daemon ~/.local/share/wa-daemon/wa-daemon
```

### 2. Pair WhatsApp

Run the daemon once from its data directory:

```sh
cd ~/.local/share/wa-daemon
./wa-daemon
```

Open WhatsApp on your phone, go to **Linked Devices**, scan the QR code printed in the terminal, then stop the daemon with `Ctrl+C`.

The session database is stored at `~/.local/share/wa-daemon/whatsapp.db`. Keep it private (`chmod 600 whatsapp.db*`).

If the device is unlinked from the phone, the daemon clears the session and exits so systemd can restart it for pairing. View the rotating QR code with:

```sh
journalctl --user -u wa-daemon.service -f
```

Do not run a second `wa-daemon` manually while `wa-daemon.service` is active; both try to bind `127.0.0.1:8080`.

### 3. Install the systemd user service


```sh
mkdir -p ~/.config/systemd/user
cp systemd/wa-daemon.service ~/.config/systemd/user/wa-daemon.service
systemctl --user daemon-reload
systemctl --user enable --now wa-daemon.service
```

Check it is running:

```sh
systemctl --user status wa-daemon.service
curl http://127.0.0.1:8080/health
```

Logs go to `journalctl --user -u wa-daemon.service`.

### 4. Install the Noctalia plugin

```sh
mkdir -p ~/.local/share/noctalia/plugins
ln -s "$PWD/whatsapp" ~/.local/share/noctalia/plugins/whatsapp
noctalia plugins lint whatsapp
noctalia msg plugins enable me/whatsapp
```

Verify it is enabled:

```sh
noctalia msg plugins list | grep whatsapp
```

### 5. Add the niri shortcut

Add key-bind to niri's `config.kdl`:

```kdl
Mod+Alt+W hotkey-overlay-title="WhatsApp" {
    spawn "noctalia" "msg" "panel-toggle" "me/whatsapp:chats";
}
```

Validate and reload:

```sh
niri validate
```

Then press `Mod+Alt+W` to open the panel.

## Usage

### Chat list

| Key | Action |
| --- | --- |
| `j` / `Down` | Move selection down |
| `k` / `Up` | Move selection up |
| `l` / `Enter` | Open selected chat |
| `Ctrl+R` | Refresh now |
| `Esc` | Close panel |

### Thread view

| Key | Action |
| --- | --- |
| `Ctrl+H` | Back to chat list |
| `Ctrl+K` / `Ctrl+J` | Scroll messages up / down |
| `Enter` | Send message |
| `Ctrl+R` | Refresh now |
| `Esc` | Close panel |

While the panel is open, it refreshes automatically once per second. Selection, open chat, typed draft, and scroll position are preserved across refreshes. The view only scrolls to the bottom when the active chat receives a new message.

## Notifications

Incoming text messages from other people trigger a D-Bus notification through Noctalia with:

- summary: chat name
- body: message text
- app name: `WhatsApp`
- timeout: 5 seconds

Your own outgoing messages do not trigger notifications. Notification behavior, toast position, history, and filtering are controlled by Noctalia's `[notification]` configuration.

## HTTP API

The daemon listens on `127.0.0.1:8080` only.

### `GET /health`

```json
{"ok":true,"chats":1}
```

### `GET /chats`

Returns chats sorted by `last_ts` descending. Each chat contains up to the last 20 messages:

```json
[
  {
    "jid": "123456789012345@lid",
    "name": "Alice",
    "last_ts": 1797954203,
    "messages": [
      {
        "id": "ABC123",
        "from_me": false,
        "text": "Hello",
        "ts": 1797954203
      }
    ]
  }
]
```

### `POST /send`

Request:

```json
{"jid":"123456789012345@lid","text":"Hello back"}
```

Success:

```json
{"ok":true}
```

Errors return `ok: false` with an `error` message.

## Development

```sh
nix develop
cd wa-daemon
cargo check
```

After editing `whatsapp/panel.luau`, toggle the panel to reload the script. After changing `whatsapp/plugin.toml`, re-enable the plugin or restart the Noctalia shell:

```sh
noctalia msg plugins disable me/whatsapp
noctalia msg plugins enable me/whatsapp
```

## Limitations

- Text messages only; media and attachments are not displayed.
- Chats are not persisted across daemon restarts.
- Only messages received while the daemon is running are cached.
- The daemon binds to localhost and has no authentication; do not expose port `8080`.
- The panel keeps at most 20 messages per chat.
