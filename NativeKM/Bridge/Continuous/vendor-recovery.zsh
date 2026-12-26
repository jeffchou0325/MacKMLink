# Sourced by image-trial.zsh. Never quit, reset, retry a transfer or read a clipboard here.
vendor_owner() {
  local daemon
  vendor_running U3MacKMLink || return 1
  daemon=$(pgrep -u "$UID" -x GoBridgeDemonU3) || return 1
  [[ "$daemon" == <-> ]] || return 1
  ioreg -p IOService -w0 -r -n SmartKMLink -l |
    grep -F "IOUserClientCreator\" = \"pid $daemon, GoBridgeDemonU3\"" >/dev/null || return 1
  print -r -- "$daemon"
}

# Consume only fixed macOS compact-log events. Scope by PID, launch window and last device open.
# Emit no raw event text, identifiers, application arguments or paths.
vendor_classify() {
  local mode="${5:-status}"
  LC_ALL=C awk -v mode="$mode" -v daemon="$1" -v start="$2" -v cutoff="$3" -v firstCutoff="$4" '
    function clear_beats() { beats=0; priorBeat=lastBeat=reply="" }
    function clear_session() {
      clear_beats()
      remote=localLogin=online=sent=0
      waiting=firstSend=""
    }
    BEGIN { prefix="GoBridgeDemonU3[" daemon ":"; clear_session() }
    index($4,prefix)==1 {
      stamp=$1 " " $2
      if (mode=="history") {
        if (stamp !~ /^[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9] [0-9][0-9]:[0-9][0-9]:[0-9][0-9][.][0-9][0-9][0-9]$/ ||
            (previous!="" && stamp < previous)) invalid=1
        previous=stamp
      }
      if (stamp < start) next
      if ($0 ~ /===Device opened===!$/) {
        clear_session(); opened=1; lost=0; openStamp=stamp
      } else if ($0 ~ /(USB Device removed!|Device closed$|close device$)/) {
        clear_session(); opened=0; lost=1
      } else if ($0 ~ /server is not connected!/ && mode=="proof" && waiting && !online && !remote && !localLogin && !sent) {
        # A failed hotkey is not itself evidence of a stall. Keep the original pending pair.
        next
      } else if ($0 ~ /(server is not connected!|Remote is suspend$|Remote app off$|[Ll]ogout|error from asynchronous (alive message write|read alive msg)|[Ss]end alive msg (error|abort)|[Rr]ead alive msg Pipe Async error)/) {
        clear_session(); lost=1
      } else if (mode=="history" && $0 ~ /(Remote device off$|receive alive msg error!|error from asynchronous data (read|write)|Read data Pipe ?Async error|Send data (abort|error))/) {
        clear_session(); lost=1
      } else if (opened) {
        if ($0 ~ / wait to recv alive msg$/) {
          clear_session(); waiting=stamp; lost=0
        } else if ($0 ~ / Remote app on$/) {
          clear_session(); online=1; lost=0
        } else if ($0 ~ / Send alive msg$/ && waiting) {
          if (!firstSend) firstSend=stamp
          else sent=1  # Additional progress makes a first-write stall ambiguous.

        } else if ($0 ~ / Send alive msg done$/) {
          sent=1
          if (online && remote && localLogin && (mode=="history" || stamp >= cutoff) && stamp != lastBeat) {
            priorBeat=lastBeat; lastBeat=stamp; beats++
          }
        } else if (mode=="history" && online && remote && localLogin &&
                   $0 ~ / Client commandID: A[17]$/) {
          # Dispatch only. The handler has not yet validated the response.
          reply=stamp
        } else if ($0 ~ / remote has login$/) {
          remote=1; clear_beats()
        } else if ($0 ~ / did login to remote$/) {
          localLogin=1; clear_beats()
        }
      }
    }
    END {
      if (invalid) print "historyUncertain"
      else if (lost) print "disconnected"
      else if (!opened) print "noOpenEvidence"
      else if (!online && waiting && !remote && !localLogin) {
        if (firstSend && firstSend < firstCutoff && !sent) {
          if (mode=="proof") print "firstHeartbeatStalled|" openStamp "|" waiting "|" firstSend
          else print "firstHeartbeatStalled"
        }
        else print "waitingFirstHeartbeat"
      }
      else if (!online || !remote || !localLogin) print "loginUnconfirmed"
      else if (beats < 2) print "heartbeatUnconfirmed"
      else if (mode=="history") print "loginPair|" priorBeat "|" lastBeat "|" reply
      else print "loginAndHeartbeat"
    }'
}

vendor_show_log() { /usr/bin/log show "$@" 2>/dev/null; }

vendor_events() {
  local scope="$1" passive=""
  shift
  if [[ "$scope" == history ]]; then
    passive='eventMessage == "Client commandID: A1" OR eventMessage == "Client commandID: A7" OR
      eventMessage == "Remote device off" OR eventMessage BEGINSWITH "receive alive msg error!" OR
      eventMessage BEGINSWITH "error from asynchronous data read" OR
      eventMessage BEGINSWITH "error from asynchronous data write" OR
      eventMessage BEGINSWITH "Read data PipeAsync error" OR eventMessage BEGINSWITH "Read data Pipe Async error" OR
      eventMessage BEGINSWITH "Send data abort" OR eventMessage BEGINSWITH "Send data error" OR'
  fi
  vendor_show_log "$@" --style compact --predicate '
    process == "GoBridgeDemonU3" AND ('"$passive"'
    eventMessage == "wait to recv alive msg" OR eventMessage == "Remote app on" OR
    eventMessage == "Remote app off" OR eventMessage == "Send alive msg" OR
    eventMessage BEGINSWITH "error from asynchronous alive message write" OR
    eventMessage BEGINSWITH "error from asynchronous read alive msg" OR
    eventMessage BEGINSWITH "Send alive msg error" OR eventMessage BEGINSWITH "Send alive msg abort" OR
    eventMessage BEGINSWITH "Read alive msg Pipe Async error" OR
    eventMessage == "remote has login" OR eventMessage == "did login to remote" OR
    eventMessage == "Send alive msg done" OR eventMessage BEGINSWITH "server is not connected!" OR
    eventMessage BEGINSWITH "USB Device removed!" OR eventMessage == "Device closed" OR
    eventMessage == "close device" OR eventMessage == "Remote is suspend" OR
    eventMessage CONTAINS[c] "logout" OR eventMessage == "===Device opened===!")'
}

vendor_log_state() {
  local daemon="$1" since="$2" cutoff firstCutoff result
  cutoff=$(date -v-10S '+%Y-%m-%d %H:%M:%S') || return 1
  firstCutoff=$(date -v-20S '+%Y-%m-%d %H:%M:%S') || return 1
  result=$(vendor_events standard --start "$since" |
    vendor_classify "$daemon" "$since" "$cutoff" "$firstCutoff" "${3:-status}") || return 1
  print -r -- "$result"
}

# Only the passive check follows the lifetime of the current process. Never feed
# historical events or timestamps into the restart proof or restoration checks.
# On failure return only a fixed reason, never ps output. Keep the final newline
# until the single-row check so command substitution cannot hide extra rows.
vendor_birth_utc() {
  local born normalized converted pattern
  local LC_ALL=C
  local -a match
  [[ "$1" == <-> && "$1" != 0 ]] || { print invalidPID; return 1; }
  born=$(LC_ALL=C TZ=UTC0 ps -p "$1" -o lstart= 2>/dev/null && print -rn -- .) ||
    { print psFailed; return 1; }
  born=${born%.}
  born=${born%$'\n'}
  [[ -n "$born" ]] || { print empty; return 1; }
  [[ "$born" != *$'\n'* ]] || { print multipleRows; return 1; }
  # C locale %c. Accept horizontal field padding only, no suffix or timezone.
  pattern='^[[:blank:]]*([A-Za-z]{3})[[:blank:]]+([A-Za-z]{3})[[:blank:]]+([0-9]{1,2})[[:blank:]]+([0-9]{2}:[0-9]{2}:[0-9]{2})[[:blank:]]+([0-9]{4})[[:blank:]]*$'
  [[ "$born" =~ "$pattern" ]] || { print unexpectedFormat; return 1; }
  normalized="$match[1] $match[2] ${(l:2::0:)match[3]} $match[4] $match[5]"
  converted=$(LC_ALL=C date -u -j -f '%a %b %d %T %Y' "$normalized" '+%a %b %d %T %Y|%Y-%m-%d %H:%M:%S' 2>/dev/null) ||
    { print dateRejected; return 1; }
  [[ "${converted%%|*}" == "$normalized" ]] || { print calendarMismatch; return 1; }
  if [[ "${2:-}" == before && ! "$born" =~ '^[A-Za-z]{3} [A-Za-z]{3} [ 0-9][0-9] [0-9]{2}:[0-9]{2}:[0-9]{2} [0-9]{4}$' ]]; then
    print -u2 "Recovery birth=$3.before.spacingNormalized"
  fi
  print -r -- "${converted#*|}"
}

vendor_history() {
  local daemon="$1" since="$2" cutoff
  setopt localoptions pipefail
  cutoff=$(date -u -v-20S '+%Y-%m-%d %H:%M:%S') || return 1
  vendor_events history --timezone UTC --start "$since+0000" |
    vendor_classify "$daemon" "$since" "" "$cutoff" history
}

vendor_note() {
  print -r -- "$1"
  print -r -- "$1" >> "$logfile"
}

verify_vendor_recovery() {
  local since="$1" daemon again state last="" owner=""
  local -i deadline=$((SECONDS+90))
  while (( SECONDS < deadline )); do
    if daemon=$(vendor_owner); then
      if [[ "$daemon" != "$owner" ]]; then
        vendor_note 'Vendor USB attached; checking session'
        owner="$daemon"
        last=""
      fi
      state=$(vendor_log_state "$daemon" "$since") || state=logUnavailable
      again=$(vendor_owner) || again=""
      if [[ "$again" == "$daemon" ]]; then
        if [[ "$state" != "$last" ]]; then
          vendor_note "Vendor session=$state"
          last="$state"
        fi
        if [[ "$state" == loginAndHeartbeat ]]; then
          vendor_note '原廠已接手 USB，觀察到遠端心跳、雙向登入及後續寫入回呼。F1 切換仍需實測。'
          return 0
        fi
        if [[ "$state" == logUnavailable ]]; then break; fi
      else
        owner=""
      fi
    else
      owner=""
    fi
    sleep 2
  done
  if vendor_owner >/dev/null; then
    vendor_note '原廠已接手 USB，尚未確認雙向登入及後續心跳。請檢查 F1。'
    return 13
  fi
  vendor_note '未確認原廠接手 USB。'
  return 12
}

# One retrospective query. The enclosing second is included by log show;
# enforce the exact half-open millisecond window before counting. No raw output.
vendor_switch_summary() {
  local main="$1" daemon="$2" start="$3" end="$4"
  setopt localoptions pipefail
  vendor_show_log --timezone UTC --start "${start%.*}+0000" --style compact --predicate '
    (process == "U3MacKMLink" AND eventMessage BEGINSWITH "receiveSwitchToRemoteXML direction=") OR
    (process == "GoBridgeDemonU3" AND (
      eventMessage == "THMFileManager onHotkeySwitch" OR eventMessage BEGINSWITH "Switch state = " OR
      eventMessage == "Client commandID: A1" OR eventMessage == "Client commandID: A7" OR
      eventMessage BEGINSWITH "server is not connected!" OR eventMessage == "Remote app off" OR
      eventMessage == "Remote device off" OR eventMessage == "Remote is suspend" OR
      eventMessage BEGINSWITH "USB Device removed!" OR eventMessage == "Device closed" OR
      eventMessage == "close device" OR eventMessage == "===Device opened===!" OR
      eventMessage BEGINSWITH "error from asynchronous alive message write" OR
      eventMessage BEGINSWITH "error from asynchronous read alive msg" OR
      eventMessage BEGINSWITH "receive alive msg error!" OR eventMessage BEGINSWITH "Send alive msg error" OR
      eventMessage BEGINSWITH "Send alive msg abort" OR eventMessage BEGINSWITH "Read alive msg Pipe Async error" OR
      eventMessage BEGINSWITH "error from asynchronous data read" OR
      eventMessage BEGINSWITH "error from asynchronous data write" OR
      eventMessage BEGINSWITH "Read data PipeAsync error" OR eventMessage BEGINSWITH "Read data Pipe Async error" OR
      eventMessage BEGINSWITH "Send data abort" OR eventMessage BEGINSWITH "Send data error"))' |
    LC_ALL=C awk -v main="$main" -v daemon="$daemon" -v start="$start" -v end="$end" '
      BEGIN { app="U3MacKMLink[" main ":"; worker="GoBridgeDemonU3[" daemon ":" }
      index($4,app)==1 || index($4,worker)==1 {
        stamp=$1 " " $2
        if (stamp !~ /^[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}:[0-9]{2}[.][0-9]{3}$/) exit 1
        if (stamp < start || stamp >= end) next
        if (index($4,app)==1) {
          if (/ receiveSwitchToRemoteXML direction=-?[0-9]+$/) xml++
        } else if (/ THMFileManager onHotkeySwitch$/) hotkey++
        else if (/ Switch state = -?[0-9]+$/) state++
        else if (/ Client commandID: A[17]$/) reply++
        else if (/ server is not connected!/) discarded++
        else if (/ ===Device opened===!$/) opened++
        else if (/ (Remote app off$|Remote device off$|Remote is suspend$|USB Device removed!|Device closed$|close device$)/) offline++
        else if (/ error from asynchronous (alive message write|read alive msg|data read|data write)/ ||
                 / (receive alive msg error!|Send (alive msg|data) (abort|error)|Read (alive msg|data) Pipe ?Async error)/) errors++
      }
      END {
        # Summarize the entire interval, never certify current health or authorize recovery.
        if (discarded || offline || errors) window="suspectedDisconnect"
        else if (opened) window="reopenedUnconfirmed"
        else if (hotkey || state || xml) window="switchActivity"
        else if (reply) window="replyOnly"
        else window="idleUnconfirmed"
        printf "Switch counts hotkey=%d state=%d xml=%d reply=%d discarded=%d offline=%d opened=%d errors=%d\n", hotkey,state,xml,reply,discarded,offline,opened,errors
        print "Switch window=" window
      }'
}
