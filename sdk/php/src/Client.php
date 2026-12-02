<?php

declare(strict_types=1);

namespace Kelivela;

final class APIException extends \RuntimeException
{
    public function __construct(
        public readonly int $status,
        public readonly string $errorCode,
        string $message,
        public readonly string $requestId = '',
        public readonly string $operationId = '',
    ) {
        parent::__construct("kelivela: {$errorCode}: {$message}");
    }
}

final class Client
{
    private readonly string $base;

    /** @var callable(string,string,array<string,string>,?string):array{0:int,1:string} */
    private $transport;

    public function __construct(
        string $baseUrl,
        private readonly string $token,
        ?callable $transport = null,
    ) {
        if ($baseUrl === '') {
            throw new \InvalidArgumentException('baseUrl is required');
        }
        if ($token === '') {
            throw new \InvalidArgumentException('token is required');
        }
        $this->base = rtrim($baseUrl, '/') . '/sandbox/v1';
        $this->transport = $transport ?? $this->curlTransport(...);
    }

    public function info(): array
    {
        return $this->request('GET', '/info');
    }

    public function createSandbox(string $key, array $body): array
    {
        $this->requireKey($key);
        return $this->request('POST', '/sandboxes', body: $body, key: $key);
    }

    public function getSandbox(string $id): array
    {
        return $this->request('GET', '/sandboxes/' . rawurlencode($id));
    }

    public function attachSandbox(string $id): array
    {
        return $this->request('POST', '/sandboxes/' . rawurlencode($id) . '/attach');
    }

    public function closeSandbox(string $id, string $key): array
    {
        $this->requireKey($key);
        return $this->request('POST', '/sandboxes/' . rawurlencode($id) . '/close', key: $key);
    }

    public function waitSandbox(string $id, float $timeoutSeconds): array
    {
        return $this->waitSandboxState($id, $timeoutSeconds, false);
    }

    public function waitSandboxClosed(string $id, float $timeoutSeconds): array
    {
        return $this->waitSandboxState($id, $timeoutSeconds, true);
    }

    private function waitSandboxState(string $id, float $timeoutSeconds, bool $closed): array
    {
        $deadline = microtime(true) + $timeoutSeconds;
        while (true) {
            $value = $this->getSandbox($id);
            $state = (string) ($value['state'] ?? '');
            $done = $closed
                ? in_array($state, ['closed', 'failed', 'cleanup_unknown'], true)
                : in_array($state, ['ready', 'closed', 'failed', 'cleanup_unknown'], true);
            if ($done) {
                return $value;
            }
            if (microtime(true) >= $deadline) {
                throw new APIException(504, 'DEADLINE_EXCEEDED', "sandbox {$id} remained {$state}");
            }
            usleep(50000);
        }
    }

    public function writeFile(string $id, string $path, string $data, string $expectedVersion = ''): array
    {
        $body = ['contentBase64' => base64_encode($data)];
        if ($expectedVersion !== '') {
            $body['expectedVersion'] = $expectedVersion;
        }
        return $this->request('PUT',
            '/sandboxes/' . rawurlencode($id) . '/files?path=' . rawurlencode($path),
            body: $body);
    }

    public function readFile(string $id, string $path): array
    {
        $value = $this->request('GET',
            '/sandboxes/' . rawurlencode($id) . '/files?path=' . rawurlencode($path));
        return [
            'data' => base64_decode((string) ($value['contentBase64'] ?? ''), true) ?: '',
            'entry' => $value,
        ];
    }

    public function listEntries(string $id, string $path = ''): array
    {
        $value = $this->request('GET',
            '/sandboxes/' . rawurlencode($id) . '/entries?path=' . rawurlencode($path));
        return is_array($value['entries'] ?? null) ? $value['entries'] : [];
    }

    public function deleteFile(string $id, string $path, bool $recursive = false): void
    {
        $suffix = $recursive ? '&recursive=true' : '';
        $this->request('DELETE',
            '/sandboxes/' . rawurlencode($id) . '/files?path=' . rawurlencode($path) . $suffix);
    }

    public function submitOperation(string $id, string $key, array $body): array
    {
        $this->requireKey($key);
        return $this->request('POST',
            '/sandboxes/' . rawurlencode($id) . '/operations', body: $body, key: $key);
    }

    public function getOperation(string $id): array
    {
        return $this->request('GET', '/operations/' . rawurlencode($id));
    }

    public function cancelOperation(string $id, string $key): array
    {
        $this->requireKey($key);
        return $this->request('POST', '/operations/' . rawurlencode($id) . '/cancel', key: $key);
    }

    public function waitOperation(string $id, float $timeoutSeconds): array
    {
        $deadline = microtime(true) + $timeoutSeconds;
        while (true) {
            $value = $this->getOperation($id);
            $state = (string) ($value['state'] ?? '');
            if (in_array($state, ['succeeded', 'failed', 'canceled', 'outcome_unknown'], true)) {
                return $value;
            }
            if (microtime(true) >= $deadline) {
                throw new APIException(504, 'DEADLINE_EXCEEDED', "operation {$id} remained {$state}");
            }
            usleep(50000);
        }
    }

    private function request(
        string $method,
        string $path,
        array $query = [],
        ?array $body = null,
        string $key = '',
    ): array {
        $url = $this->base . $path;
        if ($query !== []) {
            $url .= '?' . http_build_query($query);
        }
        $headers = ['Authorization: Bearer ' . $this->token];
        if ($key !== '') {
            $headers[] = 'Idempotency-Key: ' . $key;
        }
        $payload = null;
        if ($body !== null) {
            $payload = json_encode($body, JSON_THROW_ON_ERROR);
            $headers[] = 'Content-Type: application/json';
        }
        [$status, $text] = ($this->transport)($method, $url, $headers, $payload);
        if ($status < 200 || $status >= 300) {
            throw $this->error($status, $text);
        }
        if (trim($text) === '') {
            return [];
        }
        try {
            $value = json_decode($text, true, 512, JSON_THROW_ON_ERROR);
        } catch (\JsonException) {
            throw new APIException(502, 'UNAVAILABLE', 'invalid JSON response');
        }
        if (!is_array($value)) {
            throw new APIException(502, 'UNAVAILABLE', 'response is not a JSON object');
        }
        return $value;
    }

    private function error(int $status, string $text): APIException
    {
        try {
            $value = json_decode($text, true, 512, JSON_THROW_ON_ERROR);
        } catch (\JsonException) {
            $value = null;
        }
        if (is_array($value) && is_array($value['error'] ?? null)) {
            $detail = $value['error'];
            return new APIException($status,
                (string) ($detail['code'] ?? 'UNAVAILABLE'),
                (string) ($detail['message'] ?? ''),
                (string) ($detail['requestId'] ?? ''),
                (string) ($detail['operationId'] ?? ''));
        }
        return new APIException($status, 'UNAVAILABLE', "unexpected status {$status}");
    }

    private function requireKey(string $key): void
    {
        if ($key === '') {
            throw new \InvalidArgumentException('idempotency key is required');
        }
    }

    /** @return array{0:int,1:string} */
    private function curlTransport(string $method, string $url, array $headers, ?string $body): array
    {
        $handle = curl_init($url);
        if ($handle === false) {
            throw new APIException(503, 'UNAVAILABLE', 'curl init failed');
        }
        curl_setopt_array($handle, [
            CURLOPT_CUSTOMREQUEST => $method,
            CURLOPT_HTTPHEADER => $headers,
            CURLOPT_RETURNTRANSFER => true,
            CURLOPT_FOLLOWLOCATION => false,
            CURLOPT_CONNECTTIMEOUT => 10,
            CURLOPT_TIMEOUT => 30,
            CURLOPT_POSTFIELDS => $body,
        ]);
        $text = curl_exec($handle);
        if ($text === false) {
            $message = curl_error($handle);
            curl_close($handle);
            throw new APIException(503, 'UNAVAILABLE', $message);
        }
        $status = (int) curl_getinfo($handle, CURLINFO_RESPONSE_CODE);
        curl_close($handle);
        return [$status, (string) $text];
    }
}
