function value = kelivela_submit_operation(client, id, key, body)
  if isempty(key), error('kelivela:invalid', 'idempotencyKey is required'); end
  value = kelivela_request(client, 'POST', ['/sandboxes/' kelivela_quote(id) '/operations'], ...
                           struct(), body, key);
end
