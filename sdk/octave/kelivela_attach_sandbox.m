function value = kelivela_attach_sandbox(client, id)
  value = kelivela_request(client, 'POST', ['/sandboxes/' kelivela_quote(id) '/attach']);
end
