function [data, entry] = kelivela_read_file(client, id, path)
  value = kelivela_request(client, 'GET', ['/sandboxes/' kelivela_quote(id) '/files'], ...
                           struct('path', path));
  data = kelivela_base64decode(value.contentBase64);
  entry = value;
end
