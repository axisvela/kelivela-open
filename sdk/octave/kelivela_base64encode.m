function value = kelivela_base64encode(data)
  alphabet = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';
  data = uint8(data(:)');
  out = '';
  for i = 1:3:numel(data)
    b = [data(i), 0, 0];
    if i + 1 <= numel(data), b(2) = data(i + 1); end
    if i + 2 <= numel(data), b(3) = data(i + 2); end
    out(end + 1) = alphabet(bitshift(b(1), -2) + 1);
    out(end + 1) = alphabet(bitand(bitshift(b(1), 4), 48) + bitshift(b(2), -4) + 1);
    if i + 1 <= numel(data)
      out(end + 1) = alphabet(bitand(bitshift(b(2), 2), 60) + bitshift(b(3), -6) + 1);
    else
      out(end + 1) = '=';
    end
    if i + 2 <= numel(data)
      out(end + 1) = alphabet(bitand(b(3), 63) + 1);
    else
      out(end + 1) = '=';
    end
  end
  value = out;
end
