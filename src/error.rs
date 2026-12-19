use std::{
    error::Error,
    fmt, io,
    sync::{Mutex, MutexGuard},
};

use axum::{
    http::StatusCode,
    response::{IntoResponse, Response},
};

/// Body returned for unexpected server failures; the detail is only logged.
pub(crate) const INTERNAL_ERROR_MESSAGE: &str =
    "Something went wrong on the server. Try again in a moment.";
/// Body returned when the PDF engine fails unexpectedly.
pub(crate) const EXTERNAL_TOOL_MESSAGE: &str =
    "The PDF couldn't be processed. Try again, or export the file again and retry.";
/// Body returned for requests that do not match the API contract.
pub(crate) const INVALID_REQUEST_MESSAGE: &str =
    "PDF Tools sent a request this server couldn't use. Reload the page and try again.";
/// Body returned when every operation or upload permit is in use.
pub(crate) const BUSY_MESSAGE: &str = "The server is busy. Try again in a moment.";
pub(crate) const STORAGE_FULL_MESSAGE: &str =
    "The server is out of disk space. Free up space on the server, then try again.";
pub(crate) const UPLOAD_TOO_LARGE_MESSAGE: &str =
    "These files are larger than this server accepts. Use smaller files or fewer at once.";
pub(crate) const UPLOAD_INTERRUPTED_MESSAGE: &str =
    "The upload was interrupted. Check the connection and add the files again.";

/// Response extension marking a body written for the user. Error responses
/// without it (framework extractor rejections) are rewritten by the router.
#[derive(Clone, Copy, Debug)]
pub(crate) struct ClientMessageBody;

/// Body returned when a JSON request is larger than the server accepts.
pub(crate) const REQUEST_TOO_LARGE_MESSAGE: &str =
    "This request is too large for the server. Reload PDF Tools and try again.";

/// Longest file name shown in an error message before it is shortened.
const MAX_DISPLAY_FILE_NAME_CHARS: usize = 60;

/// Formats a client-supplied file name for an error sentence: path separators
/// and control characters are removed and long names keep their start and
/// extension around an ellipsis.
pub(crate) fn file_label(name: &str) -> String {
    let base = name.rsplit(['/', '\\']).next().unwrap_or_default();
    let cleaned = base
        .chars()
        .map(|c| if c.is_control() || c == '`' { ' ' } else { c })
        .collect::<String>();
    let cleaned = cleaned.split_whitespace().collect::<Vec<_>>().join(" ");
    if cleaned.trim_matches(['.', '-', ' ']).is_empty() {
        return "This file".to_string();
    }
    let chars = cleaned.chars().collect::<Vec<_>>();
    if chars.len() <= MAX_DISPLAY_FILE_NAME_CHARS {
        return cleaned;
    }
    let tail = 12;
    let head = MAX_DISPLAY_FILE_NAME_CHARS - tail - 1;
    let mut shortened = chars[..head].iter().collect::<String>();
    shortened.push('…');
    shortened.extend(&chars[chars.len() - tail..]);
    shortened
}

/// Result type returned by application operations.
pub type AppResult<T> = Result<T, AppError>;

pub(crate) fn lock_mutex<'a, T>(
    mutex: &'a Mutex<T>,
    resource: &'static str,
) -> AppResult<MutexGuard<'a, T>> {
    mutex
        .lock()
        .map_err(|_| AppError::Internal(format!("{resource} is unavailable after a worker panic")))
}

#[derive(Debug)]
/// Error categories mapped to stable HTTP status codes and client messages.
///
/// Client-input and capacity errors expose their stored message. Dependency and
/// internal failures retain diagnostic context for logs while returning a stable,
/// non-sensitive message to HTTP clients. Cancellation maps to HTTP conflict.
pub enum AppError {
    /// The request was syntactically valid HTTP but contained invalid input.
    BadRequest(String),
    /// The request did not match the API contract (unknown or malformed
    /// parameters). Only a stale or broken client can send one, so the detail
    /// is logged and the client receives a generic reload instruction.
    InvalidRequest(String),
    /// Invalid request data was rejected with an underlying parser cause.
    BadRequestCause {
        /// Stable message safe to return to the client.
        message: String,
        /// Original request parsing error.
        source: Box<dyn Error + Send + Sync>,
    },
    /// Input or generated output exceeded a configured safety limit.
    PayloadTooLarge(String),
    /// Capacity was temporarily unavailable.
    Unavailable(String),
    /// Server-side storage could not accept more data.
    InsufficientStorageCause {
        /// Stable message safe to return to the client.
        message: String,
        /// Original filesystem error retained for diagnostics.
        source: Box<dyn Error + Send + Sync>,
    },
    /// The request did not complete within its bounded time.
    RequestTimeout(String),
    /// The operation stopped in response to an explicit cancellation request.
    Cancelled(String),
    /// A PDF processing dependency failed.
    ExternalTool(String),
    /// A PDF processing dependency failed with an underlying cause.
    ExternalToolCause {
        /// Context describing the failed dependency operation.
        message: String,
        /// Original error returned by the dependency.
        source: Box<dyn Error + Send + Sync>,
    },
    /// An unexpected server-side operation failed.
    Internal(String),
    /// An unexpected server-side operation failed with an underlying cause.
    InternalCause {
        /// Context describing the failed operation.
        message: String,
        /// Original error returned by the dependency or system boundary.
        source: Box<dyn Error + Send + Sync>,
    },
}

impl AppError {
    /// Creates an invalid-input error.
    pub fn bad_request(message: impl Into<String>) -> Self {
        Self::BadRequest(message.into())
    }

    /// Creates an API-contract error whose detail is logged, not shown.
    pub fn invalid_request(detail: impl Into<String>) -> Self {
        Self::InvalidRequest(detail.into())
    }

    pub(crate) fn bad_request_cause(
        message: impl Into<String>,
        source: impl Error + Send + Sync + 'static,
    ) -> Self {
        Self::BadRequestCause {
            message: message.into(),
            source: Box::new(source),
        }
    }

    /// Creates a PDF processing dependency error.
    pub fn external_tool(message: impl Into<String>) -> Self {
        Self::ExternalTool(message.into())
    }

    pub(crate) fn external_tool_cause(
        message: impl Into<String>,
        source: impl Error + Send + Sync + 'static,
    ) -> Self {
        Self::ExternalToolCause {
            message: message.into(),
            source: Box::new(source),
        }
    }

    /// Creates a configured-limit error.
    pub fn payload_too_large(message: impl Into<String>) -> Self {
        Self::PayloadTooLarge(message.into())
    }

    /// Creates a temporary-capacity error.
    pub fn unavailable(message: impl Into<String>) -> Self {
        Self::Unavailable(message.into())
    }

    pub(crate) fn storage_cause(message: impl Into<String>, source: io::Error) -> Self {
        if matches!(
            source.kind(),
            io::ErrorKind::StorageFull | io::ErrorKind::QuotaExceeded
        ) {
            Self::InsufficientStorageCause {
                message: STORAGE_FULL_MESSAGE.to_string(),
                source: Box::new(source),
            }
        } else {
            Self::internal_cause(message, source)
        }
    }

    pub(crate) fn internal_cause(
        message: impl Into<String>,
        source: impl Error + Send + Sync + 'static,
    ) -> Self {
        Self::InternalCause {
            message: message.into(),
            source: Box::new(source),
        }
    }

    pub(crate) fn client_message(&self) -> &str {
        match self {
            Self::BadRequest(message)
            | Self::PayloadTooLarge(message)
            | Self::Unavailable(message)
            | Self::RequestTimeout(message)
            | Self::Cancelled(message)
            | Self::BadRequestCause { message, .. }
            | Self::InsufficientStorageCause { message, .. } => message,
            Self::InvalidRequest(_) => INVALID_REQUEST_MESSAGE,
            Self::ExternalTool(_) | Self::ExternalToolCause { .. } => EXTERNAL_TOOL_MESSAGE,
            Self::Internal(_) | Self::InternalCause { .. } => INTERNAL_ERROR_MESSAGE,
        }
    }
}

impl IntoResponse for AppError {
    fn into_response(self) -> Response {
        let status = match &self {
            AppError::BadRequest(_)
            | AppError::BadRequestCause { .. }
            | AppError::InvalidRequest(_) => StatusCode::BAD_REQUEST,
            AppError::PayloadTooLarge(_) => StatusCode::PAYLOAD_TOO_LARGE,
            AppError::Unavailable(_) => StatusCode::SERVICE_UNAVAILABLE,
            AppError::InsufficientStorageCause { .. } => StatusCode::INSUFFICIENT_STORAGE,
            AppError::RequestTimeout(_) => StatusCode::REQUEST_TIMEOUT,
            AppError::Cancelled(_) => StatusCode::CONFLICT,
            AppError::ExternalTool(_) | AppError::ExternalToolCause { .. } => {
                StatusCode::BAD_GATEWAY
            }
            AppError::Internal(_) | AppError::InternalCause { .. } => {
                StatusCode::INTERNAL_SERVER_ERROR
            }
        };

        if status.is_server_error() {
            tracing::error!(%status, error = %self, "request failed");
        } else {
            tracing::info!(%status, error = %self, "request rejected");
        }

        (
            status,
            axum::Extension(ClientMessageBody),
            self.client_message().to_owned(),
        )
            .into_response()
    }
}

impl fmt::Display for AppError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            AppError::BadRequest(message)
            | AppError::InvalidRequest(message)
            | AppError::PayloadTooLarge(message)
            | AppError::Unavailable(message)
            | AppError::RequestTimeout(message)
            | AppError::Cancelled(message)
            | AppError::ExternalTool(message)
            | AppError::Internal(message) => f.write_str(message),
            AppError::BadRequestCause { message, source }
            | AppError::InsufficientStorageCause { message, source }
            | AppError::ExternalToolCause { message, source }
            | AppError::InternalCause { message, source } => write!(f, "{message}: {source}"),
        }
    }
}

impl Error for AppError {
    fn source(&self) -> Option<&(dyn Error + 'static)> {
        match self {
            Self::BadRequestCause { source, .. }
            | Self::InsufficientStorageCause { source, .. }
            | Self::ExternalToolCause { source, .. }
            | Self::InternalCause { source, .. } => Some(source.as_ref()),
            Self::BadRequest(_)
            | Self::InvalidRequest(_)
            | Self::PayloadTooLarge(_)
            | Self::Unavailable(_)
            | Self::RequestTimeout(_)
            | Self::Cancelled(_)
            | Self::ExternalTool(_)
            | Self::Internal(_) => None,
        }
    }
}

impl From<io::Error> for AppError {
    fn from(value: io::Error) -> Self {
        Self::internal_cause("I/O operation failed", value)
    }
}

impl From<axum::extract::multipart::MultipartError> for AppError {
    fn from(value: axum::extract::multipart::MultipartError) -> Self {
        if value.status() == StatusCode::PAYLOAD_TOO_LARGE {
            Self::PayloadTooLarge(UPLOAD_TOO_LARGE_MESSAGE.to_string())
        } else {
            Self::bad_request_cause(UPLOAD_INTERRUPTED_MESSAGE, value)
        }
    }
}

impl From<tokio::task::JoinError> for AppError {
    fn from(value: tokio::task::JoinError) -> Self {
        Self::internal_cause("worker task failed", value)
    }
}

impl From<tokio::sync::AcquireError> for AppError {
    fn from(value: tokio::sync::AcquireError) -> Self {
        Self::internal_cause("worker permit became unavailable", value)
    }
}

impl From<zip::result::ZipError> for AppError {
    fn from(value: zip::result::ZipError) -> Self {
        Self::internal_cause("ZIP operation failed", value)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::Arc;

    #[test]
    fn poisoned_locks_become_contextual_errors() {
        let mutex = Arc::new(Mutex::new(()));
        let worker_mutex = mutex.clone();
        let _ = std::thread::spawn(move || {
            let _guard = worker_mutex.lock().unwrap();
            panic!("poison test mutex");
        })
        .join();

        let error = lock_mutex(&mutex, "test store").unwrap_err();
        assert_eq!(
            error.to_string(),
            "test store is unavailable after a worker panic"
        );
    }

    #[test]
    fn boundary_errors_preserve_their_original_source() {
        let error = AppError::internal_cause(
            "could not read metadata",
            io::Error::new(io::ErrorKind::PermissionDenied, "access denied"),
        );

        assert_eq!(error.to_string(), "could not read metadata: access denied");
        assert_eq!(
            error.source().map(ToString::to_string).as_deref(),
            Some("access denied")
        );
    }

    #[test]
    fn full_storage_has_an_actionable_client_error() {
        for kind in [io::ErrorKind::StorageFull, io::ErrorKind::QuotaExceeded] {
            let error = AppError::storage_cause("could not write upload", io::Error::from(kind));

            assert!(matches!(error, AppError::InsufficientStorageCause { .. }));
            assert_eq!(error.client_message(), STORAGE_FULL_MESSAGE);
            assert!(error.source().is_some());
        }
    }

    #[test]
    fn file_labels_are_short_and_safe_to_show() {
        assert_eq!(file_label(r"C:\scans\menu.pdf"), "menu.pdf");
        assert_eq!(file_label("../a`b\nc.pdf"), "a b c.pdf");
        assert_eq!(file_label("..."), "This file");
        let label = file_label(&format!("{}.pdf", "x".repeat(200)));
        assert_eq!(label.chars().count(), MAX_DISPLAY_FILE_NAME_CHARS);
        assert!(label.contains('…') && label.ends_with("xxxxxxxx.pdf"));
    }

    #[tokio::test]
    async fn server_errors_never_expose_internal_detail() {
        for (error, expected) in [
            (
                AppError::Internal("panicked at src/x.rs:12".to_string()),
                INTERNAL_ERROR_MESSAGE,
            ),
            (
                AppError::internal_cause(
                    "could not write `/data/source-sessions/source-1.pdf`",
                    io::Error::other("disk detail"),
                ),
                INTERNAL_ERROR_MESSAGE,
            ),
            (
                AppError::external_tool("PdfiumLibraryInternalError(Unknown)"),
                EXTERNAL_TOOL_MESSAGE,
            ),
            (
                AppError::invalid_request("missing field `target`"),
                INVALID_REQUEST_MESSAGE,
            ),
        ] {
            let response = error.into_response();
            assert!(response.extensions().get::<ClientMessageBody>().is_some());
            let body = axum::body::to_bytes(response.into_body(), 1024)
                .await
                .unwrap();
            assert_eq!(body, expected);
        }
    }

    #[test]
    fn caused_bad_requests_have_stable_client_messages() {
        let error = AppError::BadRequestCause {
            message: "invalid request body".to_string(),
            source: Box::new(io::Error::new(io::ErrorKind::InvalidData, "parser detail")),
        };

        assert_eq!(error.client_message(), "invalid request body");
        assert_eq!(error.to_string(), "invalid request body: parser detail");
        assert_eq!(
            error.source().map(ToString::to_string).as_deref(),
            Some("parser detail")
        );
    }
}
