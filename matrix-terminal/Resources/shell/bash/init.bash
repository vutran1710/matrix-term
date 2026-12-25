# Start-up file for bash. The app starts bash with this instead of as a login shell, so it reads what a
# login shell would, then adds @agent and the exit status mark.
[ -r /etc/profile ] && . /etc/profile
for _matrix_file in ~/.bash_profile ~/.bash_login ~/.profile; do
  if [ -r "$_matrix_file" ]; then . "$_matrix_file"; break; fi
done
unset _matrix_file
. "${MATRIX_AGENT_HOOKS%/*}/agent.sh"
_matrix_status() {
  local code=$? count
  count=$(HISTTIMEFORMAT= history 1 | awk '{print $1}')
  [ -n "$_matrix_last" ] && [ "$count" != "$_matrix_last" ] && printf '\033]133;D;%s\007' "$code"
  _matrix_last=$count
  return $code
}
PROMPT_COMMAND="_matrix_status${PROMPT_COMMAND:+; $PROMPT_COMMAND}"
