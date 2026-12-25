# Defines @agent for zsh and bash:  @agent [--name NAME] command args...
# Runs the command as usual and tells the app about its start, name and exit through a private escape
# sequence. Claude Code also gets hooks for this one run; the person's own settings are never touched.

@agent() {
  local name="" id file code found
  case "$1" in
    --name=*) name="${1#--name=}"; shift ;;
    --name) name="$2"; shift; [ $# -gt 0 ] && shift ;;
  esac
  # A name and nothing else: the command names itself.
  if [ $# -eq 0 ] && [ -n "$name" ]; then set -- "$name"; name=""; fi
  if [ $# -eq 0 ]; then
    printf 'usage: @agent [--name NAME] command args...\n' >&2
    return 2
  fi
  if ! command -v -- "$1" >/dev/null 2>&1; then
    printf '@agent: "%.60s" is not a command.\n' "$1" >&2
    printf 'Write the command as you normally would, without backticks:  @agent --name scout claude "fix the tests"\n' >&2
    return 127
  fi

  id="$$-${RANDOM}-${RANDOM}"
  file="$MATRIX_AGENT_DIR/$id"
  : > "$file"
  printf '\033]7770;start;%s;%s;%s\007' "$id" "$(printf %s "$name" | base64 | tr -d '\n')" "$(printf %s "$1" | base64 | tr -d '\n')"

  found="$1"
  shift
  # Aliases do not apply to a command held in a variable, but zsh applies them to text it evaluates.
  if [ -n "$ZSH_VERSION" ] && [ -n "${aliases[$found]}" ]; then
    case "$found" in
      claude) MATRIX_AGENT_FILE="$file" eval "claude --settings \"\$MATRIX_AGENT_HOOKS\" \"\$@\"" ;;
      *) MATRIX_AGENT_FILE="$file" eval "$found \"\$@\"" ;;
    esac
  else
    case "${found##*/}" in
      claude) MATRIX_AGENT_FILE="$file" "$found" --settings "$MATRIX_AGENT_HOOKS" "$@" ;;
      *) MATRIX_AGENT_FILE="$file" "$found" "$@" ;;
    esac
  fi
  code=$?
  printf '\033]7770;end;%s;%s\007' "$id" "$code"
  return $code
}
