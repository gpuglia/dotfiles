#!/bin/bash
# Statusline: all gray, no colors.
# Line 1: dir (~/ shortened) + git branch ... PR status + url (right)
# Line 2: ↑out ↓in CH% $cost ctx%/window  model • effort ... session title (right)
GRAY='\033[2m'
RESET='\033[0m'
g() { printf "${GRAY}%s${RESET}" "$1"; }

input=$(cat)
dir=$(echo "$input" | jq -r '.workspace.current_dir // .cwd // empty')
model=$(echo "$input" | jq -r '.model.display_name // empty')
effort=$(echo "$input" | jq -r '.effort.level // empty')

# token accounting
tin=$(echo "$input" | jq -r '.context_window.total_input_tokens // 0')
tout=$(echo "$input" | jq -r '.context_window.total_output_tokens // 0')
cache_read=$(echo "$input" | jq -r '.context_window.current_usage.cache_read_input_tokens // 0')
cache_write=$(echo "$input" | jq -r '.context_window.current_usage.cache_creation_input_tokens // 0')
used_pct=$(echo "$input" | jq -r '.context_window.used_percentage // empty')
ctx_size=$(echo "$input" | jq -r '.context_window.context_window_size // 0')
cost=$(echo "$input" | jq -r '.cost.total_cost_usd // 0')

fmt_k() { # humanize token count
  awk -v n="$1" 'BEGIN{
    if (n >= 1000000) printf "%.1fM", n/1000000;
    else if (n >= 1000) printf "%.0fk", n/1000;
    else printf "%d", n}'
}
fmt_ctx() { # e.g. 1.0M
  awk -v n="$1" 'BEGIN{ if (n >= 1000000) printf "%.1fM", n/1000000; else printf "%.0fk", n/1000 }'
}

# line 1: dir + branch
h="$HOME"
h="${h%/}"
short="$dir"
case "$dir" in
  "$h") short="~" ;;
  "$h"/*) short="~${dir#$h}" ;;
esac
branch=""
if [ -n "$dir" ]; then
  branch=$(git -C "$dir" --no-optional-locks symbolic-ref --short HEAD 2>/dev/null || git -C "$dir" --no-optional-locks rev-parse --short HEAD 2>/dev/null)
fi

# branch stats: lines added/removed vs merge-base with default branch; PR url if any
bstats=""
prurl=""
if [ -n "$dir" ] && [ -n "$branch" ]; then
  base=$(git -C "$dir" --no-optional-locks merge-base HEAD origin/main 2>/dev/null || git -C "$dir" --no-optional-locks merge-base HEAD main 2>/dev/null)
  if [ -n "$base" ]; then
    read -r added removed <<< "$(git -C "$dir" --no-optional-locks diff --numstat "$base" 2>/dev/null | awk '{a+=$1; r+=$2} END{print a+0, r+0}')"
    if [ "$added" != "0" ] || [ "$removed" != "0" ]; then
      bstats=$(printf '\033[32m+%s\033[0m \033[31m-%s\033[0m' "$added" "$removed")
    fi
  fi
  # cache PR info per branch; gh lookup is slow (~500ms)
  # cache file holds "url<TAB>state<TAB>checks<TAB>review", or "" for no-PR; entries expire so
  # new PRs and status changes get picked up
  cache_dir="${TMPDIR:-/tmp}/sl-pr-cache-v2"
  mkdir -p "$cache_dir" 2>/dev/null
  cache_key=$(printf '%s' "$dir|$branch" | md5 -q)
  cache_file="$cache_dir/$cache_key"
  cache_ttl=120   # seconds
  now=$(date +%s)
  unset cached
  if [ -f "$cache_file" ]; then
    age=$((now - $(stat -f %m "$cache_file" 2>/dev/null || echo 0)))
    [ "$age" -lt "$cache_ttl" ] && cached=$(cat "$cache_file")
  fi
  if [ -z "${cached+x}" ]; then
    # checks: CheckRun has .conclusion ("" while running), StatusContext has .state
    cached=$(cd "$dir" && gh pr view --json url,state,isDraft,reviewDecision,statusCheckRollup -q '
      [.statusCheckRollup[]? | (.conclusion // .state // "")] as $c
      | [ .url,
          (if .isDraft and .state == "OPEN" then "DRAFT" else .state end),
          (if ($c | length) == 0 then ""
           elif any($c[]; test("FAILURE|ERROR|TIMED_OUT|CANCELLED|ACTION_REQUIRED|STARTUP_FAILURE")) then "fail"
           elif any($c[]; . == "" or . == "PENDING" or . == "EXPECTED") then "pending"
           else "pass" end),
          (.reviewDecision // "")
        ] | @tsv' 2>/dev/null)
    printf '%s' "$cached" > "$cache_file"
  fi
  IFS=$'\t' read -r prurl prstate prchecks prreview <<< "$cached"
fi

# PR status badge (Nerd Font octicons): state, then checks + review while the PR is open
# glyphs as UTF-8 bytes so the file stays readable in editors without a Nerd Font
NF_PR=$'\xef\x90\x87'        # nf-oct-git_pull_request
NF_DRAFT=$'\xef\x93\x9d'     # nf-oct-git_pull_request_draft
NF_MERGED=$'\xef\x90\x99'    # nf-oct-git_merge
NF_CLOSED=$'\xef\x93\x9c'    # nf-oct-git_pull_request_closed
NF_CHECK=$'\xef\x90\xae'     # nf-oct-check
NF_X=$'\xef\x91\xa7'         # nf-oct-x
NF_PENDING=$'\xef\x91\x84'   # nf-oct-dot_fill
NF_APPROVED=$'\xef\x92\x9e'  # nf-oct-check_circle
NF_CHANGES=$'\xef\x93\x92'   # nf-oct-file_diff
NF_REVIEW=$'\xef\x91\x81'    # nf-oct-eye
c() { printf '\033[%sm%s\033[0m' "$1" "$2"; }   # $1 = color code, $2 = text
prstatus=""
if [ -n "$prurl" ]; then
  case "$prstate" in
    OPEN)   prstatus=$(c 32 "$NF_PR") ;;        # green
    DRAFT)  prstatus=$(g "$NF_DRAFT") ;;        # gray
    MERGED) prstatus=$(c 35 "$NF_MERGED") ;;    # purple
    CLOSED) prstatus=$(c 31 "$NF_CLOSED") ;;    # red
  esac
  if [ "$prstate" = "OPEN" ] || [ "$prstate" = "DRAFT" ]; then
    case "$prchecks" in
      pass)    prstatus="$prstatus $(c 32 "$NF_CHECK")" ;;
      fail)    prstatus="$prstatus $(c 31 "$NF_X")" ;;
      pending) prstatus="$prstatus $(c 33 "$NF_PENDING")" ;;
    esac
    case "$prreview" in
      APPROVED)          prstatus="$prstatus $(c 32 "$NF_APPROVED")" ;;
      CHANGES_REQUESTED) prstatus="$prstatus $(c 31 "$NF_CHANGES")" ;;
      REVIEW_REQUIRED)   prstatus="$prstatus $(g "$NF_REVIEW")" ;;
    esac
  fi
fi
line1=$(printf '\033[34m%s\033[0m' "$short")
[ -n "$branch" ] && line1="$line1 $(printf '\033[32m(%s)\033[0m' "$branch")"
[ -n "$bstats" ] && line1="$line1 $bstats"

# terminal width + right-align helper (used for PR url on line 1, title on line 2)
cols=$({ stty size </dev/tty; } 2>/dev/null | awk '{print $2}')
[ -z "$cols" ] && cols=${COLUMNS:-$(tput cols 2>/dev/null)}
strip_esc() { printf '%b' "$1" | sed $'s/\033\\[[0-9;]*m//g'; }
right_align() { # $1 = left part, $2 = right part (both may contain escapes); echoes combined
  local vl vr pad
  vl=$(strip_esc "$1"); vr=$(strip_esc "$2")
  pad=$(( ${cols:-0} - ${#vl} - ${#vr} - 4 ))   # margin for statusline padding
  if [ "$pad" -ge 2 ]; then
    printf '%s%*s%s' "$1" "$pad" '' "$2"
  else
    printf '%s  %s' "$1" "$2"
  fi
}
if [ -n "$prurl" ]; then
  right="$(g "$prurl")"
  [ -n "$prstatus" ] && right="$prstatus  $right"
  line1=$(right_align "$line1" "$right")
fi

# line 2: tokens, cache, cost, context, model • effort
line2=""
[ "$tout" != "0" ] || [ "$tin" != "0" ] && line2="$(g "↑$(fmt_k "$tout") ↓$(fmt_k "$tin")")"
# CH = cache hit ratio over input tokens
if [ "$tin" -gt 0 ] 2>/dev/null; then
  ch=$(awk -v cr="$cache_read" -v cw="$cache_write" -v i="$tin" 'BEGIN{printf "%.1f", 100*cr/(cr+cw+i)}')
  line2="$line2 $(g "CH${ch}%")"
fi
[ -n "$cost" ] && [ "$cost" != "0" ] && line2="$line2 $(g "\$$(printf '%.2f' "$cost")")"
if [ -n "$used_pct" ] && [ "$ctx_size" -gt 0 ] 2>/dev/null; then
  line2="$line2 $(g "$(printf '%.1f' "$used_pct")%/$(fmt_ctx "$ctx_size")")"
fi
[ -n "$model" ] && line2="$line2  $(g "$model")"
[ -n "$effort" ] && line2="$line2 • $(g "$effort")"

# session title, right-aligned on line 2: /rename wins over the auto title
transcript=$(echo "$input" | jq -r '.transcript_path // empty')
title=""
if [ -f "$transcript" ]; then
  title=$(grep -h '"type":"custom-title"' "$transcript" | tail -1 | jq -r '.customTitle // empty' 2>/dev/null)
  [ -z "$title" ] && title=$(grep -h '"type":"ai-title"' "$transcript" | tail -1 | jq -r '.aiTitle // empty' 2>/dev/null)
fi
[ -n "$title" ] && line2=$(right_align "$line2" "$(g "$title")")

printf '%s\n' "$line1"
printf '%s\n' "$line2"
