function value = kelivela_create_sandbox(client, key, body)
  if isempty(key), error('kelivela:invalid', 'idempotencyKey is required'); end
  value = kelivela_request(client, 'POST', '/sandboxes', struct(), body, key);
end
