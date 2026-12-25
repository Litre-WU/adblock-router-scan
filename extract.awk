/^[|][|]/ {
  line = substr($0, 3)
  p = 0
  for (k = 1; k <= length(line); k++) {
    c = substr(line, k, 1)
    if (c == "^" || c == "$") { p = k; break }
    if (c == "/" || c == "*" || c == ":") { p = -1; break }
  }
  if (p == -1) next
  if (p > 0) line = substr(line, 1, p - 1)
  if (line !~ /^[a-zA-Z0-9._-]+$/) next
  if (index(line, ".") == 0) next
  print tolower(line)
}
