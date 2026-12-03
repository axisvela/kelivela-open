function value = kelivela_info(client)
  value = kelivela_request(client, 'GET', '/info');
end
