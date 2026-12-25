# zsh reads this first because the app points ZDOTDIR here. It restores the person's own setting, loads
# their .zshenv, and adds @agent and the exit status mark. All later start-up files are read as usual.
_matrix_shell="${${(%):-%x}:A:h:h}"
if [[ -n "$MATRIX_ZDOTDIR" ]]; then export ZDOTDIR="$MATRIX_ZDOTDIR"; else unset ZDOTDIR; fi
unset MATRIX_ZDOTDIR
[[ -r "${ZDOTDIR:-$HOME}/.zshenv" ]] && source "${ZDOTDIR:-$HOME}/.zshenv"

if [[ -o interactive ]]; then
  source "$_matrix_shell/agent.sh"
  # Only after a command really ran: an empty Return keeps the old status and is no new failure.
  _matrix_preexec() { _matrix_ran=1 }
  _matrix_precmd() {
    local code=$?
    [[ -n "$_matrix_ran" ]] && printf '\033]133;D;%s\007' $code
    _matrix_ran=
  }
  preexec_functions+=(_matrix_preexec)
  precmd_functions=(_matrix_precmd $precmd_functions)
fi
unset _matrix_shell
