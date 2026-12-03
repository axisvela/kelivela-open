source("kelivela.R")

files <- list()
ready <- FALSE
closed <- FALSE
transport <- function(method, url, headers, body) {
  send <- function(status, payload) list(status = status,
    body = if (is.null(payload)) "" else jsonlite::toJSON(payload, auto_unbox = TRUE))
  path <- sub("\\?.*$", "", sub("^https?://[^/]+", "", url))
  query <- if (grepl("\\?", url)) sub("^.*\\?", "", url) else ""
  if (path == "/sandbox/v1/info") {
    return(send(200, list(protocolVersion = "0.1.0", capabilities = list("files.read"))))
  }
  if (!("Authorization: Bearer token" %in% headers)) {
    return(send(401, list(error = list(code = "UNAUTHENTICATED"))))
  }
  if (path == "/sandbox/v1/sandboxes") {
    ready <<- FALSE
    return(send(202, list(id = "sbx-1", state = "creating")))
  }
  if (path == "/sandbox/v1/sandboxes/sbx-1") {
    if (!ready) {
      ready <<- TRUE
      return(send(200, list(id = "sbx-1", state = "ready")))
    }
    return(send(200, list(id = "sbx-1", state = if (closed) "closed" else "ready")))
  }
  if (grepl("/close$", path)) {
    closed <<- TRUE
    return(send(202, list(id = "sbx-1", state = "closed")))
  }
  if (grepl("/files$", path)) {
    target <- sub(".*path=([^&]*).*", "\\1", query)
    if (method == "PUT") {
      payload <- jsonlite::fromJSON(body, simplifyVector = FALSE)
      files[[target]] <<- jsonlite::base64_dec(payload$contentBase64)
      return(send(200, list(path = target, name = target, size = length(files[[target]]))))
    }
    if (method == "DELETE") {
      files[[target]] <<- NULL
      return(send(204, NULL))
    }
    return(send(200, list(path = target, name = target,
      contentBase64 = jsonlite::base64_enc(files[[target]]))))
  }
  if (grepl("/entries$", path)) {
    entries <- lapply(names(files), function(name) list(path = name, name = name))
    return(send(200, list(entries = entries)))
  }
  if (grepl("/operations$", path)) {
    return(send(202, list(id = "op-1", sandboxId = "sbx-1", kind = "command", state = "queued")))
  }
  if (grepl("^/sandbox/v1/operations/", path)) {
    return(send(200, list(id = "op-1", sandboxId = "sbx-1", kind = "command",
      state = "succeeded", exitCode = 0)))
  }
  send(404, list(error = list(code = "NOT_FOUND")))
}

client <- kelivela_client("http://127.0.0.1:18080", "token", transport)
stopifnot(kelivela_info(client)$protocolVersion == "0.1.0")
sandbox <- kelivela_wait_sandbox(client, kelivela_create_sandbox(client, "create", list(
  templateId = "reference", templateVersion = "1", ttlSeconds = 60,
  capabilities = list("files.read", "files.write", "commands.execute"),
  requirements = list(network = "deny", isolation = "none")))$id, 2)
kelivela_write_file(client, sandbox$id, "note.txt", charToRaw("hello"))
stopifnot(rawToChar(kelivela_read_file(client, sandbox$id, "note.txt")$data) == "hello")
operation <- kelivela_wait_operation(client,
  kelivela_submit_operation(client, sandbox$id, "echo",
    list(kind = "command", argv = list("echo", "ok")))$id, 2)
stopifnot(operation$exitCode == 0)
kelivela_delete_file(client, sandbox$id, "note.txt")
error <- tryCatch(kelivela_read_file(client, sandbox$id, "note.txt"),
  kelivela_error = function(e) e)
stopifnot(inherits(error, "kelivela_error"), error$code == "NOT_FOUND")
kelivela_close_sandbox(client, sandbox$id, "close")
stopifnot(kelivela_wait_sandbox(client, sandbox$id, 2, closed = TRUE)$state == "closed")
cat("R SDK self-test passed\n")
