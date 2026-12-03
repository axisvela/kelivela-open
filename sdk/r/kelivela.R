kelivela_client <- function(base_url, token, transport = NULL, timeout = 30) {
  if (is.null(base_url) || !nzchar(base_url)) stop("baseUrl is required")
  if (is.null(token) || !nzchar(token)) stop("token is required")
  if (is.null(transport)) {
    transport <- function(method, url, headers, body) {
      handle <- curl::new_handle()
      curl::handle_setopt(handle,
        customrequest = method,
        httpheader = headers,
        postfields = body,
        followlocation = FALSE,
        timeout = timeout)
      response <- curl::curl_fetch_memory(url, handle = handle)
      list(status = response$status_code,
        body = rawToChar(response$content))
    }
  }
  list(base_url = sub("/+$", "", base_url), token = token, transport = transport)
}

kelivela_request <- function(client, method, path, query = NULL, body = NULL, key = "") {
  url <- paste0(client$base_url, "/sandbox/v1", path)
  if (!is.null(query) && length(query) > 0) {
    url <- paste0(url, "?", paste(names(query), vapply(query, utils::URLencode, ""),
      sep = "=", collapse = "&"))
  }
  headers <- c(paste0("Authorization: Bearer ", client$token))
  if (nzchar(key)) headers <- c(headers, paste0("Idempotency-Key: ", key))
  payload <- NULL
  if (!is.null(body)) {
    headers <- c(headers, "Content-Type: application/json")
    payload <- jsonlite::toJSON(body, auto_unbox = TRUE, null = "null")
  }
  response <- client$transport(method, url, headers, payload)
  if (response$status < 200 || response$status >= 300) {
    detail <- tryCatch(jsonlite::fromJSON(response$body, simplifyVector = FALSE), error = function(e) NULL)
    code <- if (!is.null(detail$error$code)) detail$error$code else "UNAVAILABLE"
    message <- if (!is.null(detail$error$message)) detail$error$message else
      paste("unexpected status", response$status)
    condition <- structure(
      list(message = paste0("kelivela: ", code, ": ", message),
        status = response$status, code = code,
        operation_id = detail$error$operationId %||% ""),
      class = c("kelivela_error", "error", "condition"))
    stop(condition)
  }
  if (!nzchar(response$body)) return(list())
  jsonlite::fromJSON(response$body, simplifyVector = FALSE)
}

`%||%` <- function(left, right) if (is.null(left)) right else left

kelivela_info <- function(client) kelivela_request(client, "GET", "/info")

kelivela_create_sandbox <- function(client, key, request) {
  if (!nzchar(key)) stop("idempotencyKey is required")
  kelivela_request(client, "POST", "/sandboxes", body = request, key = key)
}

kelivela_get_sandbox <- function(client, id) {
  kelivela_request(client, "GET", paste0("/sandboxes/", utils::URLencode(id, reserved = TRUE)))
}

kelivela_attach_sandbox <- function(client, id) {
  kelivela_request(client, "POST", paste0("/sandboxes/", utils::URLencode(id, reserved = TRUE), "/attach"))
}

kelivela_close_sandbox <- function(client, id, key) {
  if (!nzchar(key)) stop("idempotencyKey is required")
  kelivela_request(client, "POST",
    paste0("/sandboxes/", utils::URLencode(id, reserved = TRUE), "/close"), key = key)
}

kelivela_wait_sandbox <- function(client, id, timeout = 30, closed = FALSE) {
  deadline <- Sys.time() + timeout
  repeat {
    value <- kelivela_get_sandbox(client, id)
    states <- if (closed) c("closed", "failed", "cleanup_unknown") else
      c("ready", "closed", "failed", "cleanup_unknown")
    if (value$state %in% states) return(value)
    if (Sys.time() >= deadline) stop("kelivela: DEADLINE_EXCEEDED: sandbox ", id,
      " remained ", value$state)
    Sys.sleep(0.05)
  }
}

kelivela_write_file <- function(client, id, path, data, expected_version = "") {
  body <- list(contentBase64 = jsonlite::base64_enc(data))
  if (nzchar(expected_version)) body$expectedVersion <- expected_version
  kelivela_request(client, "PUT",
    paste0("/sandboxes/", utils::URLencode(id, reserved = TRUE), "/files"),
    query = list(path = path), body = body)
}

kelivela_read_file <- function(client, id, path) {
  value <- kelivela_request(client, "GET",
    paste0("/sandboxes/", utils::URLencode(id, reserved = TRUE), "/files"),
    query = list(path = path))
  list(data = jsonlite::base64_dec(value$contentBase64 %||% ""), entry = value)
}

kelivela_list_entries <- function(client, id, path = "") {
  value <- kelivela_request(client, "GET",
    paste0("/sandboxes/", utils::URLencode(id, reserved = TRUE), "/entries"),
    query = list(path = path))
  value$entries %||% list()
}

kelivela_delete_file <- function(client, id, path, recursive = FALSE) {
  query <- list(path = path)
  if (recursive) query$recursive <- "true"
  kelivela_request(client, "DELETE",
    paste0("/sandboxes/", utils::URLencode(id, reserved = TRUE), "/files"), query = query)
  invisible(NULL)
}

kelivela_submit_operation <- function(client, id, key, request) {
  if (!nzchar(key)) stop("idempotencyKey is required")
  kelivela_request(client, "POST",
    paste0("/sandboxes/", utils::URLencode(id, reserved = TRUE), "/operations"),
    body = request, key = key)
}

kelivela_wait_operation <- function(client, id, timeout = 30) {
  deadline <- Sys.time() + timeout
  repeat {
    value <- kelivela_request(client, "GET",
      paste0("/operations/", utils::URLencode(id, reserved = TRUE)))
    if (value$state %in% c("succeeded", "failed", "canceled", "outcome_unknown")) return(value)
    if (Sys.time() >= deadline) stop("kelivela: DEADLINE_EXCEEDED: operation ", id,
      " remained ", value$state)
    Sys.sleep(0.05)
  }
}
