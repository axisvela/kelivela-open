function kelivela_delete_file(client, id, path, recursive)
  if nargin < 4, recursive = false; end
  query = struct('path', path);
  if recursive, query.recursive = 'true'; end
  kelivela_request(client, 'DELETE', ['/sandboxes/' kelivela_quote(id) '/files'], query);
end
