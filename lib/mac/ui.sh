# shellcheck shell=bash
# Mac: interactive UI. gum (https://github.com/charmbracelet/gum) draws the guided mode.
# Without it, or without a terminal (tests, CI), the same functions fall back to plain
# read/printf. PI5_YES=1 answers every prompt with its default. bash 3.2.
# shellcheck disable=SC2029,SC2016 # SSH strings intentionally expand locally / remotely

ui_gum() { [[ -z "${PI5_NO_GUM:-}" && -t 0 && -t 1 ]] && have gum; }

ui_title() {
  if ui_gum; then
    gum style --border rounded --border-foreground 212 --padding "0 2" --margin "1 0 0 0" --bold "$@"
  else
    printf '\n'
    log "$*"
  fi
}

# ui_md : render markdown from stdin.
ui_md() {
  local t
  t=$(cat)
  if ui_gum; then printf '%s\n' "$t" | gum format; else printf '%s\n' "$t" | sed -e 's/\*\*//g' -e 's/^/    /'; fi
}

# ui_confirm <question> [yes|no] : default answer second; PI5_YES takes the default.
ui_confirm() {
  local q=$1 def=${2:-yes} r hint="[Y/n]"
  if [[ -n "${PI5_YES:-}" ]]; then
    [[ "$def" == yes ]]
    return
  fi
  if ui_gum; then
    if [[ "$def" == no ]]; then gum confirm --default=false "$q"; else gum confirm "$q"; fi
    return
  fi
  if [[ "$def" == no ]]; then hint="[y/N]"; fi
  read -r -p "    $q $hint " r </dev/tty
  if [[ -z "$r" ]]; then [[ "$def" == yes ]]; else [[ "$r" =~ ^[Yy] ]]; fi
}

# ui_input <prompt> [default] : prints the answer.
ui_input() {
  local prompt=$1 def=${2:-} v=""
  if [[ -n "${PI5_YES:-}" ]]; then
    printf '%s\n' "$def"
    return
  fi
  if ui_gum; then
    v=$(gum input --prompt "$prompt: " --value "$def" --width 80) || v=$def
  else
    read -r -p "    $prompt [$def]: " v </dev/tty
  fi
  printf '%s\n' "${v:-$def}"
}

# ui_choose <header> <option>... : prints the chosen option (first by default).
ui_choose() {
  local header=$1 i=1 o r
  shift
  if [[ -n "${PI5_YES:-}" ]]; then
    printf '%s\n' "$1"
    return
  fi
  if ui_gum; then
    gum choose --header "$header" "$@"
    return
  fi
  printf '    %s\n' "$header" >&2
  for o in "$@"; do
    printf '      %d) %s\n' "$i" "$o" >&2
    i=$((i + 1))
  done
  read -r -p "    choose [1]: " r </dev/tty
  r=${r:-1}
  i=1
  for o in "$@"; do
    if [[ "$i" == "$r" ]]; then
      printf '%s\n' "$o"
      return
    fi
    i=$((i + 1))
  done
  printf '%s\n' "$1"
}

# ui_spin <title> <command...> : spinner while an external command runs.
ui_spin() {
  local title=$1
  shift
  if ui_gum; then gum spin --spinner dot --title "$title" -- "$@"; else
    info "$title"
    "$@"
  fi
}

# ui_done <question> : the user confirms a manual step; "no" pauses the wizard.
ui_done() {
  if ui_confirm "${1:-Done?}"; then return 0; fi
  info "No problem. Run './pi5' again when you're ready: it resumes here."
  return 1
}
