function entries = kelivela_list_entries(client, id, path)
  if nargin < 3, path = ''; end
  value = kelivela_request(client, 'GET', ['/sandboxes/' kelivela_quote(id) '/entries'], ...
                           struct('path', path));
  entries = value.entries;
end
