use mysync_server::{router, store::Store, Registration};
use std::path::PathBuf;
use std::sync::Arc;

const HELP: &str = "mysync server

Settings (environment variables):
  MYSYNC_LISTEN        address to listen on            (default 127.0.0.1:8080)
  MYSYNC_DATA          path of the database file       (default ./mysync.sqlite)
  MYSYNC_REGISTRATION  who may create an account:
                         first   only while there is no account yet (default)
                         open    anyone who can reach the server
                         closed  nobody
  MYSYNC_ORIGINS       web origins allowed to use the API from a browser,
                       comma-separated, such as https://notes.example.org
                       (default: any)

Put it behind a reverse proxy that provides HTTPS.";

#[tokio::main]
async fn main() {
    if std::env::args().nth(1).is_some() {
        println!("{HELP}");
        return;
    }
    let listen = std::env::var("MYSYNC_LISTEN").unwrap_or_else(|_| "127.0.0.1:8080".into());
    let data = PathBuf::from(std::env::var("MYSYNC_DATA").unwrap_or_else(|_| "mysync.sqlite".into()));
    let registration = match std::env::var("MYSYNC_REGISTRATION").as_deref() {
        Ok("open") => Registration::Open,
        Ok("closed") => Registration::Closed,
        Ok("first") | Err(_) => Registration::First,
        Ok(other) => exit(&format!("MYSYNC_REGISTRATION must be first, open or closed, not {other:?}")),
    };

    let origins: Vec<String> = std::env::var("MYSYNC_ORIGINS")
        .unwrap_or_default()
        .split(',')
        .map(|o| o.trim().trim_end_matches('/').to_string())
        .filter(|o| !o.is_empty())
        .collect();

    let store = Store::open(&data, registration)
        .unwrap_or_else(|e| exit(&format!("cannot open the database {}: {e:?}", data.display())));
    let listener = tokio::net::TcpListener::bind(&listen)
        .await
        .unwrap_or_else(|e| exit(&format!("cannot listen on {listen}: {e}")));
    println!("mysync {} listening on http://{listen}, data in {}", env!("CARGO_PKG_VERSION"), data.display());

    let shutdown = async {
        let _ = tokio::signal::ctrl_c().await;
    };
    if let Err(e) = axum::serve(listener, router(Arc::new(store), &origins)).with_graceful_shutdown(shutdown).await {
        exit(&format!("server stopped: {e}"));
    }
}

fn exit(message: &str) -> ! {
    eprintln!("{message}");
    std::process::exit(1)
}
