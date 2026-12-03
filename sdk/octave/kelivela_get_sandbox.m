function value = kelivela_get_sandbox(client, id)
  value = kelivela_request(client, 'GET', ['/sandboxes/' kelivela_quote(id)]);
end
