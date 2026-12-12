# Bash completion for rwm (Ruby Workspace Manager)
# Source this file in your .bashrc or .bash_profile:
#   source "$(gem contents ruby_workspace_manager | grep rwm.bash)"

# Ask git, as rwm does: it handles worktrees and refuses repositories owned by
# another user.
_rwm_find_workspace_root() {
  git rev-parse --show-toplevel 2>/dev/null
}

# Package names come from directory names, so only plain names are offered.
_rwm_packages() {
  local root
  root="$(_rwm_find_workspace_root)"
  [[ -z "$root" ]] && return

  local dir name
  for dir in "$root"/libs/*/ "$root"/apps/*/; do
    dir="${dir%/}"
    name="${dir##*/}"
    [[ -f "$dir/Gemfile" && -n "$name" && "$name" != *[!A-Za-z0-9._-]* && "$name" != [.-]* ]] && printf '%s\n' "$name"
  done
}

# Fills COMPREPLY with the packages that start with $cur. compgen -W would
# expand each name as shell words, so the match is done here instead.
_rwm_complete_packages() {
  local name
  COMPREPLY=()
  while IFS= read -r name; do
    [[ "$name" == "$cur"* ]] && COMPREPLY+=("$name")
  done < <(_rwm_packages)
}

_rwm() {
  local cur prev words cword
  # _init_completion comes from the bash-completion package, which a stock
  # bash (macOS, minimal images) does not have.
  if declare -F _init_completion >/dev/null; then
    _init_completion || return
  else
    # Bash splits words at = and : (COMP_WORDBREAKS), so --base=main arrives
    # as three words; join them back, as _init_completion does.
    words=()
    cword=0
    local i word
    for ((i = 0; i < ${#COMP_WORDS[@]}; i++)); do
      word="${COMP_WORDS[i]}"
      # Never onto the command word (rwm) itself.
      if (( ${#words[@]} > 1 )) && [[ "$word" == "=" || "$word" == ":" || "${words[${#words[@]}-1]}" == *[=:] ]]; then
        words[${#words[@]}-1]+="$word"
      else
        words+=("$word")
      fi
      (( i == COMP_CWORD )) && cword=$(( ${#words[@]} - 1 ))
    done
    cur="${words[cword]}"
    prev="${words[cword-1]}"
  fi

  local commands="init bootstrap new info graph check list run affected cache help version"
  local global_flags="--verbose --help --version"

  # Find the command (first non-flag argument after rwm)
  local cmd="" cmd_index=0
  local i
  for ((i = 1; i < cword; i++)); do
    case "${words[i]}" in
      --verbose) ;;
      -*) ;;
      *)
        cmd="${words[i]}"
        cmd_index=$i
        break
        ;;
    esac
  done

  # No command yet — complete commands and global flags
  if [[ -z "$cmd" ]]; then
    COMPREPLY=($(compgen -W "$commands $global_flags" -- "$cur"))
    return
  fi

  # Per-command completions
  case "$cmd" in
    init)
      COMPREPLY=($(compgen -W "--vscode" -- "$cur"))
      ;;
    bootstrap | check | list | help | version)
      ;;
    new)
      local pos=$((cword - cmd_index))
      if [[ $pos -eq 1 ]]; then
        COMPREPLY=($(compgen -W "app lib" -- "$cur"))
      fi
      ;;
    info)
      local pos=$((cword - cmd_index))
      if [[ $pos -eq 1 ]]; then
        _rwm_complete_packages
      fi
      ;;
    graph)
      COMPREPLY=($(compgen -W "--dot --mermaid" -- "$cur"))
      ;;
    affected)
      case "$prev" in
        --base) ;;
        *)
          COMPREPLY=($(compgen -W "--base --committed" -- "$cur"))
          ;;
      esac
      ;;
    cache)
      local pos=$((cword - cmd_index))
      if [[ $pos -eq 1 ]]; then
        COMPREPLY=($(compgen -W "clean" -- "$cur"))
      elif [[ $pos -eq 2 ]]; then
        _rwm_complete_packages
      fi
      ;;
    run)
      local run_flags="--affected --committed --base --dry-run --no-cache --buffered --concurrency"
      case "$prev" in
        --base | --concurrency)
          # These flags expect a value; don't complete
          ;;
        *)
          # Count positional args (skip flags and flag values)
          local positionals=0
          local skip_next=false
          for ((i = cmd_index + 1; i < cword; i++)); do
            if $skip_next; then
              skip_next=false
              continue
            fi
            case "${words[i]}" in
              --base | --concurrency)
                skip_next=true
                ;;
              -*)
                ;;
              *)
                ((positionals++))
                ;;
            esac
          done

          if [[ "$cur" == -* ]]; then
            COMPREPLY=($(compgen -W "$run_flags" -- "$cur"))
          elif [[ $positionals -eq 0 ]]; then
            # First positional: task name (no completion — user-defined)
            :
          elif [[ $positionals -eq 1 ]]; then
            # Second positional: package name
            _rwm_complete_packages
          fi
          ;;
      esac
      ;;
    *)
      # Any unrecognized command is a task shortcut — offer run flags and packages
      local run_flags="--affected --committed --base --dry-run --no-cache --buffered --concurrency"
      case "$prev" in
        --base | --concurrency)
          ;;
        *)
          local positionals=0
          local skip_next=false
          for ((i = cmd_index + 1; i < cword; i++)); do
            if $skip_next; then
              skip_next=false
              continue
            fi
            case "${words[i]}" in
              --base | --concurrency)
                skip_next=true
                ;;
              -*)
                ;;
              *)
                ((positionals++))
                ;;
            esac
          done

          if [[ "$cur" == -* ]]; then
            COMPREPLY=($(compgen -W "$run_flags" -- "$cur"))
          elif [[ $positionals -eq 0 ]]; then
            _rwm_complete_packages
          fi
          ;;
      esac
      ;;
  esac
}

complete -F _rwm rwm
