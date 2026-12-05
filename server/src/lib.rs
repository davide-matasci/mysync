//! The mysync server.
//!
//! It keeps accounts and an append-only store of encrypted items. It cannot
//! read anything it stores. Apps are separate and reach it over HTTPS from
//! wherever they are hosted, so the API answers cross-origin requests.

pub mod store;

use axum::extract::{DefaultBodyLimit, Path, Query, State};
use axum::http::{header, HeaderMap, HeaderValue, Method, StatusCode};
use axum::response::{IntoResponse, Response};
use axum::routing::{get, post};
use axum::{Json, Router};
use mysync_core::protocol::{LoginRequest, RegisterRequest, SyncRequest};
use serde::Deserialize;
use serde_json::json;
use std::sync::Arc;
use store::{Store, StoreError};
use tower_http::cors::{AllowOrigin, CorsLayer};

pub use store::Registration;

/// The largest request accepted, in bytes.
const MAX_BODY: usize = 64 * 1024 * 1024;

/// `origins` lists the web origins allowed to use the API from a browser
/// (such as `https://notes.example.org`); empty means any. Sessions are sent
/// in a header, never in a cookie, so another site cannot ride on one.
pub fn router(store: Arc<Store>, origins: &[String]) -> Router {
    let allowed = if origins.is_empty() {
        AllowOrigin::any()
    } else {
        AllowOrigin::list(origins.iter().filter_map(|o| HeaderValue::from_str(o).ok()))
    };
    let cors = CorsLayer::new()
        .allow_origin(allowed)
        .allow_methods([Method::GET, Method::POST])
        .allow_headers([header::AUTHORIZATION, header::CONTENT_TYPE])
        .max_age(std::time::Duration::from_secs(86400));
    Router::new()
        .route("/", get(|| async { "mysync server" }))
        .route("/v1/health", get(health))
        .route("/v1/info", get(info))
        .route("/v1/register", post(register))
        .route("/v1/auth/params", get(auth_params))
        .route("/v1/login", post(login))
        .route("/v1/logout", post(logout))
        .route("/v1/sync", post(sync))
        .route("/v1/items/{id}/revisions", get(revisions))
        .layer(DefaultBodyLimit::max(MAX_BODY))
        .layer(cors)
        .with_state(store)
}

impl IntoResponse for StoreError {
    fn into_response(self) -> Response {
        let (status, message) = match self {
            StoreError::Invalid(what) => (StatusCode::BAD_REQUEST, what.to_string()),
            StoreError::Unauthorized => {
                (StatusCode::UNAUTHORIZED, "not signed in, or wrong username or password".into())
            }
            StoreError::RegistrationClosed => {
                (StatusCode::FORBIDDEN, "this server does not accept new accounts".into())
            }
            StoreError::UsernameTaken => (StatusCode::CONFLICT, "this username is taken".into()),
            StoreError::Internal(detail) => {
                eprintln!("internal error: {detail}");
                (StatusCode::INTERNAL_SERVER_ERROR, "server error".into())
            }
        };
        (status, Json(json!({ "error": message }))).into_response()
    }
}

type ApiResult = Result<Response, StoreError>;

fn token(headers: &HeaderMap) -> Result<&str, StoreError> {
    headers
        .get(header::AUTHORIZATION)
        .and_then(|v| v.to_str().ok())
        .and_then(|v| v.strip_prefix("Bearer "))
        .ok_or(StoreError::Unauthorized)
}

async fn health() -> &'static str {
    "ok"
}

async fn info(State(store): State<Arc<Store>>) -> ApiResult {
    let body = json!({ "version": env!("CARGO_PKG_VERSION"), "registration_open": store.registration_open()? });
    Ok(Json(body).into_response())
}

async fn register(State(store): State<Arc<Store>>, Json(request): Json<RegisterRequest>) -> ApiResult {
    store.register(&request)?;
    Ok(Json(json!({})).into_response())
}

#[derive(Deserialize)]
struct ParamsQuery {
    username: String,
}

async fn auth_params(State(store): State<Arc<Store>>, Query(query): Query<ParamsQuery>) -> ApiResult {
    Ok(Json(store.kdf_params(&query.username)?).into_response())
}

async fn login(State(store): State<Arc<Store>>, Json(request): Json<LoginRequest>) -> ApiResult {
    Ok(Json(store.login(&request)?).into_response())
}

async fn logout(State(store): State<Arc<Store>>, headers: HeaderMap) -> ApiResult {
    store.logout(token(&headers)?)?;
    Ok(Json(json!({})).into_response())
}

async fn sync(State(store): State<Arc<Store>>, headers: HeaderMap, Json(request): Json<SyncRequest>) -> ApiResult {
    let user = store.authenticate(token(&headers)?)?;
    Ok(Json(store.sync(user, &request)?).into_response())
}

async fn revisions(State(store): State<Arc<Store>>, headers: HeaderMap, Path(id): Path<String>) -> ApiResult {
    let user = store.authenticate(token(&headers)?)?;
    Ok(Json(store.revisions(user, &id)?).into_response())
}
