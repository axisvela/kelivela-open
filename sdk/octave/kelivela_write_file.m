function value = kelivela_write_file(client, id, path, data, expected_version)
  if nargin < 5, expected_version = ''; end
  body = struct('contentBase64', kelivela_base64encode(data));
  if !isempty(expected_version)
    body.expectedVersion = expected_version;
  end
  value = kelivela_request(client, 'PUT', ['/sandboxes/' kelivela_quote(id) '/files'], ...
                           struct('path', path), body);
end
