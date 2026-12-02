<?php

declare(strict_types=1);

require __DIR__ . '/../src/Client.php';

use Kelivela\APIException;
use Kelivela\Client;

$files = [];
$ready = false;
$closed = false;
$transport = static function (string $method, string $url, array $headers, ?string $body) use (&$files, &$ready, &$closed): array {
    $path = parse_url($url, PHP_URL_PATH);
    parse_str((string) parse_url($url, PHP_URL_QUERY), $query);
    $send = static fn (int $status, ?array $payload): array => [
        $status, $payload === null ? '' : json_encode($payload, JSON_THROW_ON_ERROR),
    ];
    if ($path === '/sandbox/v1/info') {
        return $send(200, ['protocolVersion' => '0.1.0', 'capabilities' => ['files.read']]);
    }
    if (!in_array('Authorization: Bearer token', $headers, true)) {
        return $send(401, ['error' => ['code' => 'UNAUTHENTICATED']]);
    }
    if ($path === '/sandbox/v1/sandboxes') {
        $ready = false;
        return $send(202, ['id' => 'sbx-1', 'state' => 'creating']);
    }
    if ($path === '/sandbox/v1/sandboxes/sbx-1') {
        if (!$ready) {
            $ready = true;
            return $send(200, ['id' => 'sbx-1', 'state' => 'ready']);
        }
        return $send(200, ['id' => 'sbx-1', 'state' => $closed ? 'closed' : 'ready']);
    }
    if (str_ends_with((string) $path, '/close')) {
        $closed = true;
        return $send(202, ['id' => 'sbx-1', 'state' => 'closed']);
    }
    if (str_ends_with((string) $path, '/files')) {
        $target = (string) ($query['path'] ?? '');
        if ($method === 'PUT') {
            $payload = json_decode((string) $body, true, 512, JSON_THROW_ON_ERROR);
            $files[$target] = base64_decode($payload['contentBase64'], true);
            return $send(200, ['path' => $target, 'name' => $target, 'size' => strlen($files[$target])]);
        }
        if ($method === 'DELETE') {
            unset($files[$target]);
            return $send(204, null);
        }
        if (!isset($files[$target])) {
            return $send(404, ['error' => ['code' => 'NOT_FOUND']]);
        }
        return $send(200, ['path' => $target, 'name' => $target,
            'size' => strlen($files[$target]), 'contentBase64' => base64_encode($files[$target])]);
    }
    if (str_ends_with((string) $path, '/entries')) {
        $entries = [];
        foreach ($files as $name => $data) {
            $entries[] = ['path' => $name, 'name' => $name, 'size' => strlen($data)];
        }
        return $send(200, ['entries' => $entries]);
    }
    if (str_ends_with((string) $path, '/operations')) {
        return $send(202, ['id' => 'op-1', 'sandboxId' => 'sbx-1', 'kind' => 'command', 'state' => 'queued']);
    }
    if (str_starts_with((string) $path, '/sandbox/v1/operations/')) {
        return $send(200, ['id' => 'op-1', 'sandboxId' => 'sbx-1', 'kind' => 'command',
            'state' => 'succeeded', 'exitCode' => 0]);
    }
    return $send(404, ['error' => ['code' => 'NOT_FOUND']]);
};

$client = new Client('http://127.0.0.1:18080', 'token', $transport);
assert($client->info()['protocolVersion'] === '0.1.0');
$sandbox = $client->waitSandbox(
    $client->createSandbox('create', [
        'templateId' => 'reference',
        'templateVersion' => '1',
        'ttlSeconds' => 60,
        'capabilities' => ['files.read', 'files.write', 'commands.execute'],
        'requirements' => ['network' => 'deny', 'isolation' => 'none'],
    ])['id'],
    2,
);
$client->writeFile($sandbox['id'], 'note.txt', 'hello');
assert($client->readFile($sandbox['id'], 'note.txt')['data'] === 'hello');
assert(count($client->listEntries($sandbox['id'])) === 1);
$operation = $client->waitOperation(
    $client->submitOperation($sandbox['id'], 'echo', ['kind' => 'command', 'argv' => ['echo', 'ok']])['id'],
    2,
);
assert($operation['exitCode'] === 0);
$client->deleteFile($sandbox['id'], 'note.txt');
try {
    $client->readFile($sandbox['id'], 'note.txt');
    throw new RuntimeException('expected missing file');
} catch (APIException $error) {
    assert($error->errorCode === 'NOT_FOUND');
}
$client->closeSandbox($sandbox['id'], 'close');
assert($client->waitSandboxClosed($sandbox['id'], 2)['state'] === 'closed');
echo "PHP SDK self-test passed\n";
