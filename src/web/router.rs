use std::{
    path::{Path, PathBuf},
    sync::Arc,
};

use axum::{
    body::Body,
    extract::{DefaultBodyLimit, MatchedPath, State},
    http::{
        header::{CACHE_CONTROL, CONTENT_LENGTH, CONTENT_TYPE},
        HeaderValue, Method, Request, StatusCode,
    },
    middleware::{self, Next},
    response::Response,
    routing::{get, post},
    Router,
};
use tower_http::{
    services::{ServeDir, ServeFile},
    trace::{DefaultOnResponse, TraceLayer},
};
use tracing::Level;

use super::megabytes_to_bytes;
use crate::{
    error::{
        AppResult, ClientMessageBody, INTERNAL_ERROR_MESSAGE, INVALID_REQUEST_MESSAGE,
        REQUEST_TOO_LARGE_MESSAGE,
    },
    AppError, AppState,
};
const MAX_LAYOUT_JSON_BYTES: usize = 64 * 1024;

/// Absolute, startup-validated directory containing the CSR frontend bundle.
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct FrontendDist(PathBuf);

impl FrontendDist {
    /// Validates an explicit frontend distribution directory.
    ///
    /// # Errors
    ///
    /// Returns an error when the path is relative, is not a directory, or does
    /// not contain the regular `app.html` entrypoint produced by the frontend build.
    pub fn validate(path: impl Into<PathBuf>) -> AppResult<Self> {
        let path = path.into();
        if !path.is_absolute() {
            return Err(AppError::Internal(format!(
                "frontend distribution path must be absolute; got `{}`",
                path.display()
            )));
        }
        if !path.is_dir() {
            return Err(AppError::Internal(format!(
                "frontend distribution directory does not exist: `{}`",
                path.display()
            )));
        }
        let entrypoint = path.join("app.html");
        if !entrypoint.is_file() {
            return Err(AppError::Internal(format!(
                "frontend distribution entrypoint does not exist: `{}`",
                entrypoint.display()
            )));
        }
        Ok(Self(path))
    }

    /// Build-checkout default used for local development and in-process tests.
    pub fn development_default_path() -> PathBuf {
        Path::new(env!("CARGO_MANIFEST_DIR")).join("frontend/dist")
    }

    fn development_default_unchecked() -> Self {
        Self(Self::development_default_path())
    }

    fn path(&self) -> &Path {
        &self.0
    }

    fn entrypoint(&self) -> PathBuf {
        self.0.join("app.html")
    }
}

/// Builds the application router.
///
/// `max_upload_mb` limits each multipart request when present. Passing `None`
/// disables Axum's default body limit; operation-specific limits still apply.
/// Background jobs expose status and download routes under `/jobs`; cancelling a
/// running job is cooperative, while cancelling a completed job releases its
/// retained download.
///
/// # Errors
///
/// Returns an error when the configured upload limit cannot be represented in
/// bytes.
pub fn app(state: Arc<AppState>, max_upload_mb: Option<usize>) -> AppResult<Router> {
    app_with_frontend_dist(
        state,
        max_upload_mb,
        FrontendDist::development_default_unchecked(),
    )
}

/// Builds the application router with an explicit validated frontend bundle.
///
/// # Errors
///
/// Returns an error when the configured upload limit cannot be represented in
/// bytes.
pub fn app_with_frontend_dist(
    state: Arc<AppState>,
    max_upload_mb: Option<usize>,
    frontend_dist: FrontendDist,
) -> AppResult<Router> {
    let frontend_entry = ServeFile::new(frontend_dist.entrypoint());
    let frontend_assets = ServeDir::new(frontend_dist.path());
    // Watched development builds may leave release sidecars behind. Only
    // production builds serve the compressed assets generated during release.
    #[cfg(not(debug_assertions))]
    let frontend_assets = frontend_assets.precompressed_gzip();
    let multipart_routes = Router::new()
        .route("/pdf/inspect", post(super::pdf_ops::inspect))
        .route("/convert", post(super::convert::convert))
        .route("/api/yard-sign/sources", post(super::pdf_ops::yard_source))
        .route("/api/yard-sign", post(super::pdf_ops::yard_sign))
        .route("/merge", post(super::pdf_ops::merge))
        .route("/split", post(super::pdf_ops::split))
        .route("/gang-up/analyze", post(super::gang_up::analyze))
        .route("/gang-up/export", post(super::gang_up::export_pdf))
        .route("/jobs", post(super::jobs::create))
        .route_layer(middleware::from_fn_with_state(
            state.clone(),
            limit_multipart_uploads,
        ));
    let multipart_routes = match max_upload_mb {
        Some(max_upload_mb) => multipart_routes.layer(DefaultBodyLimit::max(megabytes_to_bytes(
            "MAX_UPLOAD_MB",
            max_upload_mb,
        )?)),
        None => multipart_routes.layer(DefaultBodyLimit::disable()),
    };
    let impose_intake_route = Router::new()
        .route("/gang-up/sources", post(super::gang_up::prepare_source))
        .route("/pdf/workspaces", post(super::pages::prepare))
        .route_layer(middleware::from_fn_with_state(
            state.clone(),
            limit_multipart_uploads,
        ))
        .layer(DefaultBodyLimit::disable());
    let operation_routes = Router::new()
        .route(
            "/api/yard-sign/sources/{id}/previews",
            post(super::pdf_ops::yard_preview).layer(DefaultBodyLimit::max(MAX_LAYOUT_JSON_BYTES)),
        )
        .route(
            "/pdf/workspaces/{id}/previews",
            post(super::pages::thumbnails).layer(DefaultBodyLimit::max(MAX_LAYOUT_JSON_BYTES)),
        )
        .route(
            "/gang-up/sources/{id}/order",
            post(super::pages::order_source).layer(DefaultBodyLimit::max(MAX_LAYOUT_JSON_BYTES)),
        )
        .route(
            "/gang-up/layout",
            post(super::gang_up::layout).layer(DefaultBodyLimit::max(MAX_LAYOUT_JSON_BYTES)),
        )
        .route(
            "/gang-up/presets",
            get(super::gang_up_catalog::presets)
                .post(super::gang_up_catalog::create_preset)
                .layer(DefaultBodyLimit::max(MAX_LAYOUT_JSON_BYTES)),
        )
        .route(
            "/gang-up/presets/{id}",
            axum::routing::put(super::gang_up_catalog::update_preset)
                .delete(super::gang_up_catalog::delete_preset)
                .layer(DefaultBodyLimit::max(MAX_LAYOUT_JSON_BYTES)),
        )
        .route(
            "/gang-up/recent-jobs",
            get(super::gang_up_catalog::recent_jobs)
                .post(super::gang_up_catalog::create_recent_job)
                .layer(DefaultBodyLimit::max(MAX_LAYOUT_JSON_BYTES)),
        )
        .route(
            "/gang-up/recent-jobs/{id}",
            axum::routing::delete(super::gang_up_catalog::delete_recent_job),
        )
        .route(
            "/gang-up/sources/{id}",
            axum::routing::delete(super::gang_up::delete_source),
        )
        .route(
            "/gang-up/sources/{id}/lease",
            axum::routing::put(super::gang_up::renew_source),
        )
        .route(
            "/gang-up/sources/{id}/preview/{page}",
            get(super::gang_up::preview_source_page),
        )
        .route(
            "/gang-up/sources/{id}/previews",
            post(super::gang_up::preview_source_pages)
                .layer(DefaultBodyLimit::max(MAX_LAYOUT_JSON_BYTES)),
        )
        .route("/jobs/{id}/download", get(super::jobs::download));

    Ok(Router::new()
        .route("/health", get(health))
        .route_service("/", frontend_entry)
        .merge(multipart_routes)
        .merge(impose_intake_route)
        .merge(operation_routes)
        .route(
            "/jobs/{id}",
            get(super::jobs::status).delete(super::jobs::cancel),
        )
        .layer(middleware::from_fn(humanize_unhandled_errors))
        .layer(
            TraceLayer::new_for_http()
                .make_span_with(|request: &axum::http::Request<Body>| {
                    let route = request
                        .extensions()
                        .get::<MatchedPath>()
                        .map(MatchedPath::as_str)
                        .unwrap_or("fallback");
                    tracing::info_span!("request", method = %request.method(), %route)
                })
                .on_response(DefaultOnResponse::new().level(Level::INFO)),
        )
        .with_state(state)
        .fallback_service(frontend_assets)
        .layer(middleware::from_fn(frontend_cache_headers)))
}

/// Cache policy for the frontend bundle. The HTML shell must be revalidated so
/// a reload picks up a new build; files under `/assets/<content hash>/` never
/// change once published, so browsers may keep them for a year.
async fn frontend_cache_headers(request: Request<Body>, next: Next) -> Response {
    let is_read = matches!(*request.method(), Method::GET | Method::HEAD);
    let path = request.uri().path();
    let is_frontend_entry = is_read && (path == "/" || path.ends_with(".html"));
    let is_hashed_asset = is_read && is_content_hashed_asset(path);
    let mut response = next.run(request).await;

    if is_frontend_entry {
        response
            .headers_mut()
            .insert(CACHE_CONTROL, HeaderValue::from_static("no-cache"));
    } else if is_hashed_asset
        && (response.status().is_success() || response.status() == StatusCode::NOT_MODIFIED)
    {
        response.headers_mut().insert(
            CACHE_CONTROL,
            HeaderValue::from_static("public, max-age=31536000, immutable"),
        );
    }

    response
}

/// Length of the hex content hash `frontend/build.mjs` uses for asset folders.
const ASSET_HASH_LEN: usize = 16;

/// True for `/assets/<16 lowercase hex>/<file>`, the layout produced by the
/// frontend build. Anything else under `/assets` keeps default caching.
fn is_content_hashed_asset(path: &str) -> bool {
    let Some(rest) = path.strip_prefix("/assets/") else {
        return false;
    };
    let Some((hash, file)) = rest.split_once('/') else {
        return false;
    };
    hash.len() == ASSET_HASH_LEN
        && hash
            .bytes()
            .all(|byte| byte.is_ascii_digit() || (b'a'..=b'f').contains(&byte))
        && !file.is_empty()
        && !file.ends_with('/')
}

/// Replaces bodies of error responses that did not come from [`AppError`]
/// (framework rejections such as malformed JSON, a wrong method, or an
/// oversized JSON body) with a sentence for the user, logging the original.
async fn humanize_unhandled_errors(request: Request<Body>, next: Next) -> Response {
    let response = next.run(request).await;
    let status = response.status();
    if !(status.is_client_error() || status.is_server_error())
        || response.extensions().get::<ClientMessageBody>().is_some()
    {
        return response;
    }
    let (mut parts, body) = response.into_parts();
    let detail = axum::body::to_bytes(body, 4 * 1024)
        .await
        .map(|bytes| String::from_utf8_lossy(&bytes).into_owned())
        .unwrap_or_default();
    let message = if status.is_server_error() {
        tracing::error!(%status, detail, "request failed outside the application error path");
        INTERNAL_ERROR_MESSAGE
    } else {
        tracing::info!(%status, detail, "request rejected before reaching its handler");
        if status == StatusCode::PAYLOAD_TOO_LARGE {
            REQUEST_TOO_LARGE_MESSAGE
        } else {
            INVALID_REQUEST_MESSAGE
        }
    };
    parts.headers.remove(CONTENT_LENGTH);
    parts.headers.insert(
        CONTENT_TYPE,
        HeaderValue::from_static("text/plain; charset=utf-8"),
    );
    Response::from_parts(parts, Body::from(message))
}

async fn limit_multipart_uploads(
    State(state): State<Arc<AppState>>,
    request: Request<Body>,
    next: Next,
) -> AppResult<Response> {
    let _upload_permit = state.admit_upload()?;
    Ok(next.run(request).await)
}

async fn health() -> &'static str {
    "ok"
}

#[cfg(test)]
mod tests {
    use super::*;
    use axum::body::Body;
    use tower::ServiceExt;

    #[test]
    fn app_rejects_upload_limits_that_overflow_bytes() {
        let Some(pdfium) = crate::test_pdfium() else {
            return;
        };
        let state = Arc::new(AppState::for_tests(pdfium.shared()).unwrap());

        assert!(app(state, usize::MAX.into()).is_err());
    }

    #[tokio::test]
    async fn frontend_bundle_is_served_from_explicit_directory() {
        let Some(pdfium) = crate::test_pdfium() else {
            return;
        };
        let root = std::env::temp_dir().join(format!(
            "pdf-tools-frontend-delivery-{}-{}",
            std::process::id(),
            std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .unwrap()
                .as_nanos()
        ));
        std::fs::create_dir_all(root.join("assets/test-build")).unwrap();
        std::fs::write(root.join("app.html"), "<title>PDF Tools</title>").unwrap();
        for name in [
            "elm.js",
            "bootstrap.js",
            "bridge.js",
            "da-components.js",
            "app.css",
        ] {
            std::fs::write(root.join("assets/test-build").join(name), name).unwrap();
        }
        let state = Arc::new(AppState::for_tests(pdfium.shared()).unwrap());
        let router =
            app_with_frontend_dist(state, None, FrontendDist::validate(&root).unwrap()).unwrap();
        for (url, content_type, body) in [
            ("/", "text/html", "<title>PDF Tools</title>"),
            ("/assets/test-build/elm.js", "javascript", "elm.js"),
            (
                "/assets/test-build/bootstrap.js",
                "javascript",
                "bootstrap.js",
            ),
            ("/assets/test-build/bridge.js", "javascript", "bridge.js"),
            (
                "/assets/test-build/da-components.js",
                "javascript",
                "da-components.js",
            ),
            ("/assets/test-build/app.css", "text/css", "app.css"),
        ] {
            let response = router
                .clone()
                .oneshot(Request::get(url).body(Body::empty()).unwrap())
                .await
                .unwrap();
            assert_eq!(response.status(), axum::http::StatusCode::OK, "{url}");
            assert!(
                response.headers()[axum::http::header::CONTENT_TYPE]
                    .to_str()
                    .unwrap()
                    .contains(content_type),
                "{url}"
            );
            assert_eq!(
                axum::body::to_bytes(response.into_body(), 1024)
                    .await
                    .unwrap(),
                body
            );
        }
        let response = router
            .oneshot(Request::get("/missing.js").body(Body::empty()).unwrap())
            .await
            .unwrap();
        assert_eq!(response.status(), axum::http::StatusCode::NOT_FOUND);
        std::fs::remove_dir_all(root).unwrap();
    }

    #[tokio::test]
    async fn frontend_shell_revalidates_and_hashed_assets_are_immutable() {
        let router = Router::new()
            .route("/", get(|| async { "frontend" }))
            .route("/app.html", get(|| async { "frontend" }))
            .route("/health", get(health))
            .route("/assets/0123456789abcdef/elm.js", get(|| async { "elm" }))
            .route("/assets/test-build/elm.js", get(|| async { "elm" }))
            .route("/assets/0123456789ABCDEF/elm.js", get(|| async { "elm" }))
            .layer(middleware::from_fn(frontend_cache_headers));
        let cache_control = |url: &'static str| {
            let router = router.clone();
            async move {
                let response = router
                    .oneshot(Request::get(url).body(Body::empty()).unwrap())
                    .await
                    .unwrap();
                (
                    response.status(),
                    response
                        .headers()
                        .get(CACHE_CONTROL)
                        .map(|value| value.to_str().unwrap().to_string()),
                )
            }
        };

        for url in ["/", "/app.html"] {
            assert_eq!(
                cache_control(url).await,
                (StatusCode::OK, Some("no-cache".to_string())),
                "{url}"
            );
        }
        assert_eq!(
            cache_control("/assets/0123456789abcdef/elm.js").await,
            (
                StatusCode::OK,
                Some("public, max-age=31536000, immutable".to_string())
            )
        );
        for url in [
            "/health",
            "/assets/test-build/elm.js",
            "/assets/0123456789ABCDEF/elm.js",
        ] {
            assert_eq!(cache_control(url).await, (StatusCode::OK, None), "{url}");
        }
        assert_eq!(
            cache_control("/assets/0123456789abcdef/missing.js").await,
            (StatusCode::NOT_FOUND, None),
            "missing hashed assets are not cached"
        );
    }

    #[test]
    fn only_build_hash_folders_count_as_content_hashed() {
        assert!(is_content_hashed_asset("/assets/04179b8310606da9/app.css"));
        assert!(!is_content_hashed_asset("/assets/04179b8310606da9/"));
        assert!(!is_content_hashed_asset("/assets/04179b8310606da/app.css"));
        assert!(!is_content_hashed_asset("/assets/04179b8310606dag/app.css"));
        assert!(!is_content_hashed_asset("/assets/app.css"));
        assert!(!is_content_hashed_asset("/app.html"));
    }

    #[tokio::test]
    async fn framework_rejections_get_user_facing_bodies() {
        #[derive(serde::Deserialize)]
        struct Body2 {
            _value: u32,
        }
        let router = Router::new()
            .route(
                "/json",
                post(|axum::Json(_): axum::Json<Body2>| async { "ok" }),
            )
            .route(
                "/app-error",
                get(|| async { Err::<(), _>(AppError::bad_request("Choose one PDF.")) }),
            )
            .layer(DefaultBodyLimit::max(16))
            .layer(middleware::from_fn(humanize_unhandled_errors));
        let send = |request: Request<Body>| {
            let router = router.clone();
            async move {
                let response = router.oneshot(request).await.unwrap();
                let status = response.status();
                let body = axum::body::to_bytes(response.into_body(), 4096)
                    .await
                    .unwrap();
                (status, String::from_utf8(body.to_vec()).unwrap())
            }
        };
        let json = |body: &'static str| {
            Request::post("/json")
                .header(CONTENT_TYPE, "application/json")
                .body(Body::from(body))
                .unwrap()
        };

        let (status, body) = send(json("not json")).await;
        assert_eq!(status, StatusCode::BAD_REQUEST);
        assert_eq!(body, INVALID_REQUEST_MESSAGE);
        let (status, body) = send(json("{\"_value\": \"x\"}")).await;
        assert_eq!(status, StatusCode::UNPROCESSABLE_ENTITY);
        assert_eq!(body, INVALID_REQUEST_MESSAGE);
        let (status, body) = send(json("{\"_value\": 1, \"padding\": \"xxxxxxxx\"}")).await;
        assert_eq!(status, StatusCode::PAYLOAD_TOO_LARGE);
        assert_eq!(body, REQUEST_TOO_LARGE_MESSAGE);
        let (status, body) = send(Request::get("/json").body(Body::empty()).unwrap()).await;
        assert_eq!(status, StatusCode::METHOD_NOT_ALLOWED);
        assert_eq!(body, INVALID_REQUEST_MESSAGE);
        let (status, body) = send(Request::get("/app-error").body(Body::empty()).unwrap()).await;
        assert_eq!(
            (status, body.as_str()),
            (StatusCode::BAD_REQUEST, "Choose one PDF.")
        );
    }
}
