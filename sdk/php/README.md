# KELIVELA PHP SDK

PHP 8.2+ client for the draft `/sandbox/v1` protocol.

```php
use Kelivela\Client;

$client = new Client('http://127.0.0.1:18080', $token);
$sandbox = $client->waitSandbox(
    $client->createSandbox('run-123', [
        'templateId' => 'reference',
        'templateVersion' => '1',
        'ttlSeconds' => 60,
        'capabilities' => ['files.read', 'files.write', 'commands.execute'],
        'requirements' => ['network' => 'deny', 'isolation' => 'none'],
    ])['id'],
    10,
);
$client->writeFile($sandbox['id'], 'note.txt', 'hello');
$operation = $client->waitOperation(
    $client->submitOperation($sandbox['id'], 'echo', [
        'kind' => 'command', 'argv' => ['echo', 'hello'],
    ])['id'],
    10,
);
$client->closeSandbox($sandbox['id'], 'close-123');
```

Errors are thrown as `APIException` with HTTP status, code, request ID, and
optional operation ID. The SDK performs no provider selection and does not
prove isolation.

## Test

```sh
php tests/client_test.php
```
