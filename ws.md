# Lightweight WhatsApp Dropdown for niri + Noctalia v5

A minimal setup that pairs a local Rust daemon (`whatsapp-rust` + `axum`) with a Noctalia v5 Luau dropdown plugin, toggled via `Mod+W` in `niri`.

---

## Architecture

1. **Backend (`wa-daemon`)**: Runs as a `systemd --user` service. Uses `whatsapp-rust` to connect via the WhatsApp Web multi-device protocol, stores session keys in `whatsapp.db` (SQLite), caches the last 20 messages per chat in memory, and serves two HTTP endpoints on `127.0.0.1:8080`:
   - `GET /chats` — returns JSON array of chats and recent messages.
   - `POST /send` — sends a text message (`{ "jid": "...", "text": "..." }`).
2. **Frontend (Noctalia v5 plugin)**: A Luau plugin (`me/whatsapp`) that fetches from `http://127.0.0.1:8080/chats`, renders a scrollable dropdown panel, and sends replies via `POST /send`.
3. **Keybind (`niri`)**: `Mod+W` runs `noctalia msg panel-toggle me/whatsapp:chats`.

---

## 1. Build the Rust Backend (`wa-daemon`)

### Create the project
```bash
mkdir -p ~/projects/wa-daemon/src
cd ~/projects/wa-daemon
```

### `Cargo.toml`
```toml
[package]
name = "wa-daemon"
version = "0.1.0"
edition = "2024"

[dependencies]
whatsapp-rust = "0.9"
tokio = { version = "1", features = ["macros", "rt-multi-thread", "signal"] }
axum = "0.8"
serde = { version = "1", features = ["derive"] }
```

### `src/main.rs`
```rust
use axum::{
    extract::State,
    http::StatusCode,
    routing::{get, post},
    Json, Router,
};
use serde::{Deserialize, Serialize};
use std::{
    collections::HashMap,
    sync::Arc,
    time::{SystemTime, UNIX_EPOCH},
};
use tokio::sync::RwLock;
use whatsapp_rust::prelude::*;

#[derive(Clone, Serialize)]
struct Message {
    from_me: bool,
    text: String,
    time: u64,
}

#[derive(Clone, Serialize)]
struct Chat {
    jid: String,
    name: String,
    messages: Vec<Message>,
}

type ChatStore = Arc<RwLock<HashMap<String, Chat>>>;

#[derive(Clone)]
struct AppState {
    chats: ChatStore,
    client: Arc<Client>,
}

#[derive(Deserialize)]
struct SendRequest {
    jid: String,
    text: String,
}

#[tokio::main]
async fn main() -> Result<(), Box<dyn std::error::Error>> {
    let chats: ChatStore = Arc::new(RwLock::new(HashMap::new()));
    let chats_for_events = chats.clone();

    let bot = Bot::builder()
        .with_backend(SqliteStore::open("whatsapp.db").await?)
        .on_qr_code(|code, _timeout| async move {
            println!("Scan to pair (WhatsApp -> Linked Devices):\n{code}");
        })
        .on_message(move |ctx| {
            let chats = chats_for_events.clone();
            async move {
                let Some(text) = ctx.message.text_content() else {
                    return;
                };

                let jid = ctx.info.source.chat.to_string();
                let name = if ctx.info.push_name.is_empty() {
                    ctx.info.source.chat.user.clone()
                } else {
                    ctx.info.push_name.clone()
                };

                let msg = Message {
                    from_me: ctx.info.source.is_from_me,
                    text: text.to_string(),
                    time: ctx.info.timestamp.timestamp() as u64,
                };

                let mut store = chats.write().await;
                let chat = store.entry(jid.clone()).or_insert_with(|| Chat {
                    jid,
                    name,
                    messages: Vec::new(),
                });
                chat.messages.push(msg);
                if chat.messages.len() > 20 {
                    let excess = chat.messages.len() - 20;
                    chat.messages.drain(0..excess);
                }
            }
        })
        .build()
        .await?;

    let handle = bot.spawn();
    let state = AppState {
        chats,
        client: handle.client(),
    };

    let app = Router::new()
        .route("/chats", get(get_chats))
        .route("/send", post(send_message))
        .with_state(state);

    let listener = tokio::net::TcpListener::bind("127.0.0.1:8080").await?;
    println!("Listening on http://127.0.0.1:8080");

    axum::serve(listener, app)
        .with_graceful_shutdown(async {
            let _ = tokio::signal::ctrl_c().await;
        })
        .await?;

    handle.shutdown().await;
    Ok(())
}

async fn get_chats(State(state): State<AppState>) -> Json<Vec<Chat>> {
    let store = state.chats.read().await;
    Json(store.values().cloned().collect())
}

async fn send_message(
    State(state): State<AppState>,
    Json(req): Json<SendRequest>,
) -> StatusCode {
    let Ok(jid) = req.jid.parse::<Jid>() else {
        return StatusCode::BAD_REQUEST;
    };

    let msg = wa::Message {
        conversation: Some(req.text.clone()),
        ..Default::default()
    };

    if state.client.send_message(jid, msg).await.is_err() {
        return StatusCode::INTERNAL_SERVER_ERROR;
    }

    let now = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_secs())
        .unwrap_or(0);

    let mut store = state.chats.write().await;
    if let Some(chat) = store.get_mut(&req.jid) {
        chat.messages.push(Message {
            from_me: true,
            text: req.text,
            time: now,
        });
    }

    StatusCode::OK
}
```

### Build & Pair
*(Note: Because `whatsapp-rust` is at `0.9`, minor field names can shift between releases. If `cargo build` complains about a field name, run `cargo check` and adjust it to match the locked crate version.)*

```bash
cargo build --release
mkdir -p ~/.local/share/wa-daemon
cp target/release/wa-daemon ~/.local/share/wa-daemon/
cd ~/.local/share/wa-daemon
./wa-daemon
```

1. Open WhatsApp on your phone → **Linked Devices** → scan the QR code (or link with the printed code).
2. In another terminal, verify the API works:
```bash
# List chats (wait for a message to arrive first)
curl http://127.0.0.1:8080/chats | jq

# Send a test message
curl -X POST http://127.0.0.1:8080/send \
  -H "Content-Type: application/json" \
  -d '{"jid":"34600000000@s.whatsapp.net","text":"hey from noctalia"}'
```
3. Stop it with `Ctrl+C` once paired (`whatsapp.db` is now saved in `~/.local/share/wa-daemon/`).

---

## 2. Run as a `systemd --user` Service

Create `~/.config/systemd/user/wa-daemon.service`:

```ini
[Unit]
Description=WhatsApp local HTTP daemon for Noctalia
After=network-online.target

[Service]
ExecStart=%h/.local/share/wa-daemon/wa-daemon
WorkingDirectory=%h/.local/share/wa-daemon
Restart=on-failure
RestartSec=5

[Install]
WantedBy=default.target
```

Enable and start it:
```bash
systemctl --user daemon-reload
systemctl --user enable --now wa-daemon.service
systemctl --user status wa-daemon.service
```

---

## 3. Create the Noctalia v5 Plugin

### Directory layout
```bash
mkdir -p ~/.local/share/noctalia/plugins/me/whatsapp
```

```text
~/.local/share/noctalia/plugins/me/whatsapp/
├── plugin.toml
├── panel.luau
└── widget.luau   # optional bar icon
```

### `plugin.toml`
```toml
id = "me/whatsapp"
name = "WhatsApp Quick Dropdown"
version = "0.1.0"
plugin_api = 3
author = "me"
description = "Lightweight WhatsApp conversation switcher"

[[panel]]
id = "chats"
entry = "panel.luau"

[[widget]]
id = "icon"
entry = "widget.luau"
```

### `panel.luau` (Skeleton)
Check the exact `ui.*` and HTTP helper names against your installed Noctalia v5 minor version's docs. Start with dummy data to test the layout, then hook up `GET /chats` and `POST /send` to `http://127.0.0.1:8080`.

```lua
local chats = {
    { jid = "1", name = "Alex", messages = { { from_me = false, text = "On my way!" } } },
    { jid = "2", name = "Linux Group", messages = { { from_me = false, text = "Anyone on niri?" } } },
}

function update()
    -- Fetch JSON from http://127.0.0.1:8080/chats and update `chats`
end

function render()
    local rows = {}
    for _, chat in ipairs(chats) do
        local last = chat.messages[#chat.messages]
        local preview = last and last.text or ""
        table.insert(rows, ui.button({
            text = chat.name .. " — " .. preview,
            onClick = function()
                -- Select this chat / open reply view
            end,
        }))
    end

    return ui.column({
        ui.input({
            placeholder = "Filter chats or reply...",
            selectAll = true,
        }),
        ui.scroll(rows),
    })
end
```

### Enable and test the plugin
```bash
noctalia msg plugins enable me/whatsapp
noctalia msg panel-toggle me/whatsapp:chats
```

---

## 4. Bind `Mod+W` in `niri`

Add this to your `niri` `config.kdl`:

```kdl
binds {
    Mod+W { spawn "noctalia" "msg" "panel-toggle" "me/whatsapp:chats"; }
}
```

Reload `niri` (it usually auto-reloads on save) and press `Mod+W` to toggle the dropdown.

---

## Recommended Next Steps
- **Persist chat history:** Currently `chats` is an in-memory `HashMap`, so it starts empty after a restart until new messages arrive. Store incoming/sent messages in a separate SQLite table (in `whatsapp.db` or a second DB file) to keep history across reboots.
- **Filter & send flow:** In `panel.luau`, add a `selected_jid` state variable so clicking a chat switches the scroll view to that thread's messages and makes the input box POST to `/send`.
- **Unread badge:** Use `widget.luau` to poll `/chats` or a tiny `/unread` endpoint and display the count on your bar.
- **No voice/video calls:** WhatsApp Web protocols do not support calls natively—use `scrcpy` or Waydroid if you ever need desktop calls.