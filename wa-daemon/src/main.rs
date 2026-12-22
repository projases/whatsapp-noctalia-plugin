use axum::{
    extract::State,
    http::StatusCode,
    routing::{get, post},
    Json, Router,
};
use serde::{Deserialize, Serialize};
use std::{collections::HashMap, net::SocketAddr, sync::Arc};
use tokio::sync::RwLock;
use whatsapp_rust::prelude::*;

// --- domain types ---

#[derive(Clone, Debug, Serialize)]
struct Message {
    id: String,        // message id (for dedupe later)
    from_me: bool,
    text: String,
    ts: u64,           // unix seconds
}

#[derive(Clone, Debug, Serialize)]
struct Chat {
    jid: String,
    name: String,
    last_ts: u64,
    messages: Vec<Message>, // capped (e.g. last 20)
}

type ChatStore = Arc<RwLock<HashMap<String, Chat>>>;

#[derive(Clone)]
struct AppState {
    chats: ChatStore,
    client: Arc<Client>, // handle to whatsapp-rust client for sending
}

// --- api types ---

#[derive(Deserialize)]
struct SendRequest {
    jid: String,
    text: String,
}

#[derive(Serialize)]
struct SendResponse {
    ok: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    error: Option<String>,
}

#[derive(Serialize)]
struct HealthResponse {
    ok: bool,
    chats: usize,
}

// --- entrypoint ---

#[tokio::main]
async fn main() -> Result<(), Box<dyn std::error::Error>> {
    let chats: ChatStore = Arc::new(RwLock::new(HashMap::new()));

    // 1) Build WhatsApp bot/client
    //    - SqliteStore::open("whatsapp.db")
    //    - on_qr_code: print QR/link code for first pairing
    //    - on_message: extract text + metadata, upsert chat, append message (cap N)
    let bot = Bot::builder()
        .with_backend(SqliteStore::open("whatsapp.db").await?)
        .on_qr_code(|code, _timeout| async move {
            println!("Scan to pair (WhatsApp -> Linked Devices):\n{code}");
        })
        .on_message({
            let chats = chats.clone();
            move |_ctx| {
                let _chats = chats.clone();
                async move {
                    // TODO: map incoming event -> Message { id, from_me, text, ts }
                    // TODO: upsert Chat by jid, update name/last_ts, push msg, trim to N
                }
            }
        })
        .build()
        .await?;

    // 2) Spawn bot and capture client handle for sends
    let handle = bot.spawn();
    let state = AppState {
        chats,
        client: handle.client(),
    };

    // 3) HTTP API (localhost only)
    let app = Router::new()
        .route("/health", get(get_health))
        .route("/chats", get(get_chats))
        .route("/send", post(send_message))
        .with_state(state);

    let addr: SocketAddr = "127.0.0.1:8080".parse()?;
    let listener = tokio::net::TcpListener::bind(addr).await?;
    println!("wa-daemon listening on http://{addr}");

    axum::serve(listener, app)
        .with_graceful_shutdown(shutdown_signal())
        .await?;

    // 4) Graceful shutdown
    handle.shutdown().await;
    Ok(())
}

// --- handlers ---

async fn get_health(State(state): State<AppState>) -> Json<HealthResponse> {
    let chats = state.chats.read().await;
    Json(HealthResponse {
        ok: true,
        chats: chats.len(),
    })
}

async fn get_chats(State(state): State<AppState>) -> Json<Vec<Chat>> {
    let store = state.chats.read().await;
    // TODO: collect + sort by last_ts desc (map iteration order is random)
    let mut items: Vec<Chat> = store.values().cloned().collect();
    items.sort_by(|a, b| b.last_ts.cmp(&a.last_ts));
    Json(items)
}

async fn send_message(
    State(state): State<AppState>,
    Json(req): Json<SendRequest>,
) -> (StatusCode, Json<SendResponse>) {
    // TODO: validate req (non-empty text, parse jid)
    // TODO: build wa::Message and send via state.client.send_message(jid, msg)
    // TODO: on success append echoed outgoing Message to store; return ok/error
    let _ = (state, req);
    (
        StatusCode::NOT_IMPLEMENTED,
        Json(SendResponse {
            ok: false,
            error: Some("not implemented".into()),
        }),
    )
}

// --- helpers ---

async fn shutdown_signal() {
    let _ = tokio::signal::ctrl_c().await;
    println!("shutdown signal received");
}

fn _now_ts() -> u64 {
    // TODO: SystemTime::now().duration_since(UNIX_EPOCH).as_secs()
    0
}

fn _append_message(_store: &mut HashMap<String, Chat>, _chat: Chat, _msg: Message) {
    // TODO: insert/update chat, push msg, trim to max N (e.g. 20)
}
