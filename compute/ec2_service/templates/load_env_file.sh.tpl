# Export the app env file literally, matching Docker --env-file semantics:
# values are not shell-evaluated, so characters such as &, ;, $, quotes, or
# spaces in a value (e.g. a database URL with query parameters) are kept
# as-is instead of being parsed by the shell.
while IFS= read -r RVN_ENV_LINE || [ -n "$RVN_ENV_LINE" ]; do
  case "$RVN_ENV_LINE" in
    [A-Za-z_]*=*) export "$${RVN_ENV_LINE%%=*}=$${RVN_ENV_LINE#*=}" ;;
  esac
done < "${env_file_path}"
unset RVN_ENV_LINE
