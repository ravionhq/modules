printf '%s' '${manual_start_command_base64}' | base64 -d > "${start_command_path}"
chmod 600 "${start_command_path}"

cat > "${app_runner_path}" <<'APP_RUNNER'
#!/bin/bash
set -euo pipefail
# Supervisord starts the app without a login environment; give the start
# command the same root-shell semantics as the deploy commands.
export HOME="$${HOME:-/root}"
${env_file_load_script}
if [ -s "${source_working_directory_path}" ]; then
  cd "$(cat "${source_working_directory_path}")"
fi
START_COMMAND=$(cat "${start_command_path}")
exec /bin/bash -lc "$START_COMMAND"
APP_RUNNER
chmod 755 "${app_runner_path}"

${supervisor_program_script}

echo "Manual deploy $DEPLOY_ID complete; supervisord is managing ${supervisor_program}"
