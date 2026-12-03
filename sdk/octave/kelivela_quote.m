function value = kelivela_quote(value)
  value = regexprep(value, '([^A-Za-z0-9_.~-])', '%$1');
end
