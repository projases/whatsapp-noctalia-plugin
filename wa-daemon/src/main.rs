use axum::{
    extract::State,
    http::StatusCode,
    routing::{get, post},
    Json, Router,
};
use serde::{Deserialize, Serialize};
use std::{
    collections::HashMap,
    net::SocketAddr,
    sync::Arc,
    time::{SystemTime, UNIX_EPOCH},
};
use tokio::sync::RwLock;
use whatsapp_rust::prelude::*;
use zbus::zvariant::Value;

const MAX_MESSAGES: usize = 20;

#[derive(Clone, Debug, Serialize)]
struct Message {
    id: String,
    from_me: bool,
    text: String,
    ts: u64,
}

#[derive(Clone, Debug, Serialize)]
struct Chat {
    jid: String,
    name: String,
    last_ts: u64,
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

#[tokio::main]
async fn main() -> Result<(), Box<dyn std::error::Error>> {
    let chats: ChatStore = Arc::new(RwLock::new(HashMap::new()));

    let bot = Bot::builder()
        .with_backend(SqliteStore::open("whatsapp.db").await?)
        .on_qr_code(|code, _timeout| async move {
            println!("Scan to pair (WhatsApp -> Linked Devices):\n{code}");
            if let Ok(qr) = qrcode::QrCode::new(&code) {
                use qrcode::render::unicode;
                println!("{}", qr.render::<unicode::Dense1x2>().build());
            }
        })
        .on_message({
            let chats = chats.clone();
            move |ctx| {
                let chats = chats.clone();
                async move {
                    let Some(text) = ctx.message.text_content() else {
                        return;
                    };
                    let text = text.to_string();
                    let from_me = ctx.info.source.is_from_me;

                    let jid = ctx.info.source.chat.to_string();
                    let name = if ctx.info.push_name.is_empty() {
                        ctx.info.source.chat.user_base().to_string()
                    } else {
                        ctx.info.push_name.to_string()
                    };

                    let msg = Message {
                        id: ctx.info.id.to_string(),
                        from_me,
                        text: text.clone(),
                        ts: ctx.info.timestamp.as_secs().max(0) as u64,
                    };

                    let mut store = chats.write().await;
                    append_message(&mut store, jid, Some(name.clone()), msg);
                    drop(store);

                    if !from_me {
                        tokio::spawn(async move {
                            notify_incoming(&name, &text).await;
                        });
                    }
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

    let _ = handle.shutdown().await;
    Ok(())
}

async fn get_health(State(state): State<AppState>) -> Json<HealthResponse> {
    let chats = state.chats.read().await;
    Json(HealthResponse {
        ok: true,
        chats: chats.len(),
    })
}

async fn get_chats(State(state): State<AppState>) -> Json<Vec<Chat>> {
    let store = state.chats.read().await;
    let mut items: Vec<Chat> = store.values().cloned().collect();
    items.sort_by(|a, b| b.last_ts.cmp(&a.last_ts));
    Json(items)
}

async fn send_message(
    State(state): State<AppState>,
    Json(req): Json<SendRequest>,
) -> (StatusCode, Json<SendResponse>) {
    if req.text.trim().is_empty() {
        return (
            StatusCode::BAD_REQUEST,
            Json(SendResponse {
                ok: false,
                error: Some("empty text".into()),
            }),
        );
    }

    let Ok(jid) = req.jid.parse::<Jid>() else {
        return (
            StatusCode::BAD_REQUEST,
            Json(SendResponse {
                ok: false,
                error: Some("invalid jid".into()),
            }),
        );
    };

    let sent = match state.client.send_text(jid.clone(), req.text.clone()).await {
        Ok(sent) => sent,
        Err(err) => {
            return (
                StatusCode::INTERNAL_SERVER_ERROR,
                Json(SendResponse {
                    ok: false,
                    error: Some(err.to_string()),
                }),
            );
        }
    };

    let msg = Message {
        id: sent.message_id.to_string(),
        from_me: true,
        text: req.text,
        ts: now_ts(),
    };

    let jid_str = sent.to.to_string();
    let mut store = state.chats.write().await;
    append_message(&mut store, jid_str, None, msg);

    (
        StatusCode::OK,
        Json(SendResponse {
            ok: true,
            error: None,
        }),
    )
}

async fn shutdown_signal() {
    let _ = tokio::signal::ctrl_c().await;
    println!("shutdown signal received");
}

async fn notify_incoming(name: &str, text: &str) {
    let result = async {
        let connection = zbus::Connection::session().await?;
        let actions: Vec<&str> = Vec::new();
        let hints: HashMap<&str, Value<'static>> = HashMap::new();
        connection
            .call_method(
                Some("org.freedesktop.Notifications"),
                "/org/freedesktop/Notifications",
                Some("org.freedesktop.Notifications"),
                "Notify",
                &(
                    "WhatsApp",
                    0u32,
                    "",
                    name,
                    text,
                    actions,
                    hints,
                    5000i32,
                ),
            )
            .await?;
        Ok::<_, zbus::Error>(())
    }
    .await;

    if let Err(err) = result {
        eprintln!("notification failed: {err}");
    }
}

fn now_ts() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_secs())
        .unwrap_or(0)
}

fn append_message(store: &mut HashMap<String, Chat>, jid: String, name: Option<String>, msg: Message) {
    let ts = msg.ts;
    let fallback = name
        .as_deref()
        .filter(|n| !n.is_empty())
        .map(|n| n.to_string())
        .unwrap_or_else(|| jid.split('@').next().unwrap_or(&jid).to_string());
    let chat = store.entry(jid.clone()).or_insert_with(|| Chat {
        jid,
        name: fallback,
        last_ts: ts,
        messages: Vec::new(),
    });

    if let Some(name) = name
        && !name.is_empty()
    {
        chat.name = name;
    }
    chat.last_ts = chat.last_ts.max(ts);
    chat.messages.push(msg);
    if chat.messages.len() > MAX_MESSAGES {
        let excess = chat.messages.len() - MAX_MESSAGES;
        chat.messages.drain(0..excess);
    }
}
