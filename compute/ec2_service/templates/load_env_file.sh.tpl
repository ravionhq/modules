# Export the app env file literally, matching Docker --env-file semantics:
# values are not shell-evaluated, so characters such as &, ;, $, quotes, or
# spaces in a value (e.g. a database URL with query parameters) are kept
# as-is instead of being parsed by the shell. Lines are read in a command
# substitution subshell and re-emitted as %q-quoted exports, so the loader
# leaves no variable of its own behind and cannot shadow or unset an app
# variable of any name.
eval "$(
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in
      [A-Za-z_]*=*) printf 'export %q\n' "$line" ;;
    esac
  done < "${env_file_path}"
)"
