import std/[json, strutils, tables, uri]
import kelivela

var files = initTable[string, string]()

proc transport(httpMethod, url: string, headers: seq[(string, string)],
    body: string): (int, string) =
  let parsed = parseUri(url)
  let path = parsed.path
  var target = ""
  for item in parsed.query.split('&'):
    if item.startsWith("path="):
      target = decodeUrl(item[5 .. ^1])
  let send = proc(status: int, payload: JsonNode): (int, string) =
    (status, if payload.isNil: "" else: $payload)
  if path == "/sandbox/v1/sandboxes":
    return send(202, %*{"id": "sbx-1", "state": "creating"})
  if path == "/sandbox/v1/sandboxes/sbx-1":
    return send(200, %*{"id": "sbx-1", "state": "ready"})
  if path.endsWith("/files"):
    if httpMethod == "PUT":
      files[target] = parseJson(body)["contentBase64"].getStr
      return send(200, %*{"path": target, "name": target, "size": 5})
    if httpMethod == "DELETE":
      files.del(target)
      return send(204, nil)
    return send(200, %*{"path": target, "name": target, "contentBase64": files[target]})
  if path.endsWith("/entries"):
    var entries = newJArray()
    for name in files.keys:
      entries.add(%*{"path": name, "name": name})
    return send(200, %*{"entries": entries})
  if path.endsWith("/operations"):
    return send(202, %*{"id": "op-1", "sandboxId": "sbx-1", "kind": "command", "state": "queued"})
  if path.startsWith("/sandbox/v1/operations/"):
    return send(200, %*{"id": "op-1", "sandboxId": "sbx-1", "kind": "command",
      "state": "succeeded", "exitCode": 0})
  send(404, %*{"error": {"code": "NOT_FOUND"}})

let client = newClient("http://127.0.0.1:18080", "token", transport)
doAssert client.createSandbox("create", %*{"templateId": "reference"}).isNil == false
doAssert client.waitSandbox("sbx-1", 2000)["state"].getStr == "ready"
discard client.writeFile("sbx-1", "note.txt", "hello")
doAssert client.readFile("sbx-1", "note.txt")[0] == "hello"
let operation = client.waitOperation(
  client.submitOperation("sbx-1", "echo", %*{"kind": "command", "argv": ["echo", "ok"]})["id"].getStr,
  2000)
doAssert operation["exitCode"].getInt == 0
client.deleteFile("sbx-1", "note.txt")
echo "Nim SDK self-test passed"
