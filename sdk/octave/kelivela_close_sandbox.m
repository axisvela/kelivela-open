function value = kelivela_close_sandbox(client, id, key)
  if isempty(key), error('kelivela:invalid', 'idempotencyKey is required'); end
  value = kelivela_request(client, 'POST', ['/sandboxes/' kelivela_quote(id) '/close'], ...
                           struct(), [], key);
end
