function value = kelivela_base64decode(text)
  alphabet = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';
  values = [];
  for i = 1:numel(text)
    index = strfind(alphabet, text(i));
    if isempty(index)
      break;
    end
    values(end + 1) = index - 1;
  end
  out = uint8([]);
  for i = 1:4:numel(values)
    chunk = values(i:min(i + 3, numel(values)));
    out(end + 1) = bitor(bitshift(chunk(1), 2), bitshift(chunk(2), -4));
    if numel(chunk) > 2
      out(end + 1) = bitor(bitshift(bitand(chunk(2), 15), 4), bitshift(chunk(3), -2));
    end
    if numel(chunk) > 3
      out(end + 1) = bitor(bitshift(bitand(chunk(3), 3), 6), chunk(4));
    end
  end
  value = out;
end
