//! The HTTP interface, end to end, without a network.

use axum::body::Body;
use axum::http::{Request, StatusCode};
use http_body_util::BodyExt;
use mysync_core::crypto::{self, KdfParams};
use mysync_core::Replica;
use mysync_server::store::{Registration, Store};
use serde_json::{json, Value};
use std::sync::Arc;
use tower::ServiceExt;

async fn call(app: &axum::Router, method: &str, path: &str, token: Option<&str>, body: Value) -> (StatusCode, Value) {
    let mut request = Request::builder().method(method).uri(path).header("content-type", "application/json");
    if let Some(token) = token {
        request = request.header("authorization", format!("Bearer {token}"));
    }
    let body = if method == "GET" { Body::empty() } else { Body::from(body.to_string()) };
    let response = app.clone().oneshot(request.body(body).unwrap()).await.unwrap();
    let status = response.status();
    let bytes = response.into_body().collect().await.unwrap().to_bytes();
    (status, serde_json::from_slice(&bytes).unwrap_or(Value::Null))
}

fn app(registration: Registration) -> axum::Router {
    mysync_server::router(Arc::new(Store::in_memory(registration).unwrap()), &[])
}

fn registration(username: &str, auth_key: &[u8; 32]) -> Value {
    json!({
        "username": username,
        "kdf": KdfParams::with_salt(b"0123456789abcdef"),
        "auth_key": crypto::encode(auth_key),
        "wrapped_master_key": "wrapped",
    })
}

#[tokio::test]
async fn register_sign_in_and_sync() {
    let app = app(Registration::First);
    let (status, info) = call(&app, "GET", "/v1/info", None, Value::Null).await;
    assert_eq!((status, &info["registration_open"]), (StatusCode::OK, &json!(true)));

    let (status, _) = call(&app, "POST", "/v1/register", None, registration("Davide", &[1; 32])).await;
    assert_eq!(status, StatusCode::OK);

    // The name is case-insensitive, and the parameters come back as stored.
    let (_, kdf) = call(&app, "GET", "/v1/auth/params?username=DAVIDE", None, Value::Null).await;
    assert_eq!(kdf, json!(KdfParams::with_salt(b"0123456789abcdef")));

    let wrong = json!({ "username": "davide", "auth_key": crypto::encode(&[2; 32]) });
    assert_eq!(call(&app, "POST", "/v1/login", None, wrong).await.0, StatusCode::UNAUTHORIZED);

    let right = json!({ "username": "davide", "auth_key": crypto::encode(&[1; 32]) });
    let (status, login) = call(&app, "POST", "/v1/login", None, right).await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(login["wrapped_master_key"], "wrapped");
    let token = login["token"].as_str().unwrap();

    let mut device = Replica::new([5; 32]);
    let fields = json!({ "text": "over http" }).as_object().unwrap().clone();
    let id = device.create("note", fields, 1).unwrap();
    let request = serde_json::to_value(device.begin_sync().unwrap()).unwrap();
    let (status, response) = call(&app, "POST", "/v1/sync", Some(token), request).await;
    assert_eq!(status, StatusCode::OK);
    let outcome = device.finish_sync(&serde_json::from_value(response).unwrap()).unwrap();
    assert_eq!(outcome.pushed, 1);

    let (status, history) = call(&app, "GET", &format!("/v1/items/{id}/revisions"), Some(token), Value::Null).await;
    assert_eq!((status, history.as_array().unwrap().len()), (StatusCode::OK, 1));

    assert_eq!(call(&app, "POST", "/v1/logout", Some(token), json!({})).await.0, StatusCode::OK);
    let (status, _) = call(&app, "POST", "/v1/sync", Some(token), json!({ "since": 0, "changes": [] })).await;
    assert_eq!(status, StatusCode::UNAUTHORIZED);
}

#[tokio::test]
async fn sync_needs_a_session() {
    let app = app(Registration::First);
    let body = json!({ "since": 0, "changes": [] });
    assert_eq!(call(&app, "POST", "/v1/sync", None, body.clone()).await.0, StatusCode::UNAUTHORIZED);
    assert_eq!(call(&app, "POST", "/v1/sync", Some("nonsense"), body).await.0, StatusCode::UNAUTHORIZED);
}

#[tokio::test]
async fn only_the_first_account_can_be_created_by_default() {
    let app = app(Registration::First);
    assert_eq!(call(&app, "POST", "/v1/register", None, registration("first", &[1; 32])).await.0, StatusCode::OK);
    let (status, _) = call(&app, "POST", "/v1/register", None, registration("second", &[1; 32])).await;
    assert_eq!(status, StatusCode::FORBIDDEN);
    assert_eq!(call(&app, "GET", "/v1/info", None, Value::Null).await.1["registration_open"], false);
}

#[tokio::test]
async fn usernames_are_unique_and_accounts_are_separate() {
    let app = app(Registration::Open);
    assert_eq!(call(&app, "POST", "/v1/register", None, registration("a", &[1; 32])).await.0, StatusCode::OK);
    assert_eq!(call(&app, "POST", "/v1/register", None, registration("A", &[9; 32])).await.0, StatusCode::CONFLICT);
    assert_eq!(call(&app, "POST", "/v1/register", None, registration("b", &[2; 32])).await.0, StatusCode::OK);

    let mut tokens = Vec::new();
    for (name, key) in [("a", [1u8; 32]), ("b", [2u8; 32])] {
        let body = json!({ "username": name, "auth_key": crypto::encode(&key) });
        tokens.push(call(&app, "POST", "/v1/login", None, body).await.1["token"].as_str().unwrap().to_string());
    }
    let change = json!({ "since": 0, "changes": [{ "id": "x", "base_rev": 0, "deleted": false, "blob": "AAAA" }] });
    assert_eq!(call(&app, "POST", "/v1/sync", Some(&tokens[0]), change).await.0, StatusCode::OK);
    let (_, seen_by_b) = call(&app, "POST", "/v1/sync", Some(&tokens[1]), json!({ "since": 0, "changes": [] })).await;
    assert_eq!(seen_by_b["items"], json!([]));
}

#[tokio::test]
async fn unknown_usernames_get_stable_made_up_parameters() {
    let app = app(Registration::First);
    let (status, first) = call(&app, "GET", "/v1/auth/params?username=nobody", None, Value::Null).await;
    let (_, again) = call(&app, "GET", "/v1/auth/params?username=nobody", None, Value::Null).await;
    let (_, other) = call(&app, "GET", "/v1/auth/params?username=somebody", None, Value::Null).await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(first, again);
    assert_ne!(first["salt"], other["salt"]);
}

#[tokio::test]
async fn browsers_on_other_origins_are_let_in_only_if_allowed() {
    let preflight = |app: axum::Router, origin: &'static str| async move {
        let request = Request::builder()
            .method("OPTIONS")
            .uri("/v1/sync")
            .header("origin", origin)
            .header("access-control-request-method", "POST")
            .header("access-control-request-headers", "authorization,content-type")
            .body(Body::empty())
            .unwrap();
        let response = app.oneshot(request).await.unwrap();
        response.headers().get("access-control-allow-origin").map(|v| v.to_str().unwrap().to_string())
    };
    let store = || Arc::new(Store::in_memory(Registration::First).unwrap());

    let open = mysync_server::router(store(), &[]);
    assert_eq!(preflight(open, "https://anywhere.example").await.as_deref(), Some("*"));

    let limited = mysync_server::router(store(), &["https://notes.example.org".to_string()]);
    let allowed = preflight(limited.clone(), "https://notes.example.org").await;
    assert_eq!(allowed.as_deref(), Some("https://notes.example.org"));
    assert_eq!(preflight(limited, "https://evil.example").await, None);
}
