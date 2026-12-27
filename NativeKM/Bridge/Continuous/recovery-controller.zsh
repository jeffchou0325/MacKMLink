# Pure control flow. The entry point supplies the operating system functions;
# tests supply isolated doubles and never load the live entry point.
recovery_run() {
  local mode="$1" device main daemon since current proof next proof_time
  local -i start=$SECONDS deadline=$((SECONDS+90))
  [[ "$mode" == --observe-only || "$mode" == --observe-switch-60s || "$mode" == --recover-once ]] || return 2
  recovery_lock || return 4
  device=$(recovery_device) || return 5
  main=$(recovery_main) || return 5
  daemon=$(vendor_owner) || return 5
  recovery_guard "$device" "$main" "$daemon" || return 5
  if [[ "$mode" != --recover-once ]]; then
    recovery_observe "$device" "$main" "$daemon" "$mode"
    return $?
  fi
  # Historical evidence must never authorize intervention.
  since=$(recovery_since) || return 5
  # Leave the original driver in control during its first-heartbeat grace period.
  while true; do
    proof=$(vendor_log_state "$daemon" "$since" proof) || return 6
    recovery_guard "$device" "$main" "$daemon" || return 5
    (( SECONDS < deadline )) || return 9
    [[ "$mode" == --recover-once && "$proof" == waitingFirstHeartbeat ]] || break
    (( SECONDS-start < 25 )) || return 6
    sleep 2 || return 8
  done
  case "$proof" in
    firstHeartbeatStalled\|?*\|?*\|?*) print 'Recovery evidence=firstHeartbeatStalled' ;;
    loginAndHeartbeat) print 'Recovery evidence=loginAndHeartbeat'; return 0 ;;
    waitingFirstHeartbeat|noOpenEvidence|loginUnconfirmed|heartbeatUnconfirmed|disconnected)
      print "Recovery evidence=$proof"; return 6 ;;
    *) print 'Recovery evidence=insufficient'; return 6 ;;
  esac
  [[ "$mode" == --recover-once ]] || return 7
  # Two independent reads of the same open/wait/send epoch before showing the prompt.
  proof_time=$SECONDS
  sleep 3 || return 8
  recovery_guard "$device" "$main" "$daemon" || return 5
  next=$(vendor_log_state "$daemon" "$since" proof) || return 6
  [[ "$next" == "$proof" ]] && (( SECONDS-proof_time >= 3 && SECONDS < deadline )) || return 6
  recovery_guard "$device" "$main" "$daemon" || return 5
  recovery_consent || return 8
  # In particular do not act if the original driver re-opened under the same PID.
  recovery_guard "$device" "$main" "$daemon" || return 5
  next=$(vendor_log_state "$daemon" "$since" proof) || return 6
  [[ "$next" == "$proof" ]] || return 6
  recovery_guard "$device" "$main" "$daemon" || return 5
  (( SECONDS >= start && SECONDS < deadline )) || return 9
  print 'Recovery requesting one normal quit'
  recovery_original_device="$device"
  recovery_armed=1
  recovery_quit "$main" || return 10
  recovery_start_once || return 11
  # From here on no further launch is permitted, regardless of the outcome.
  while (( SECONDS < deadline )); do
    [[ "$(recovery_device)" == "$device" ]] || return 5
    current=$(vendor_owner) || { sleep 2; continue; }
    [[ "$current" != "$daemon" ]] || return 11
    local new_main
    new_main=$(recovery_main) || return 11
    [[ "$new_main" != "$main" ]] || return 11
    recovery_guard "$device" "$new_main" "$current" || return 5
    while (( SECONDS < deadline )); do
      next=$(vendor_log_state "$current" "$recovery_epoch") || return 13
      recovery_guard "$device" "$new_main" "$current" || return 5
      (( SECONDS < deadline )) || return 13
      case "$next" in
        loginAndHeartbeat) print 'Recovery loginAndHeartbeat; verify F1'; return 0 ;;
        firstHeartbeatStalled) return 13 ;;
      esac
      sleep 2
    done
  done
  return 13
}

# If the quit signal was sent, allow normal shutdown, never force it. An EXIT
# trap also calls this on interruption. Consume the launch budget BEFORE open.
recovery_start_once() {
  (( recovery_armed == 1 )) || return 1
  local -i until_stop=$((SECONDS+25))
  while ! recovery_stopped; do
    (( SECONDS < until_stop )) || { recovery_armed=0; return 1; }
    sleep 1
  done
  recovery_armed=0
  recovery_epoch=$(recovery_now) || return 1
  [[ "$(recovery_device)" == "$recovery_original_device" ]] || return 1
  recovery_stopped || return 1
  recovery_open
}

# All log times in this branch are UTC. Compute freshness after the scan so
# a slow query cannot turn earlier write callbacks into a current signal.
observation_clock() {
  zmodload zsh/datetime || return 1
  local -x TZ=UTC0 LC_ALL=C
  local -F 6 now=$EPOCHREALTIME
  local -i sec=$now
  local -i ms=$(( (now-sec)*1000 ))
  local cutoff end
  local -i offset=${1:--10}
  strftime -s cutoff '%Y-%m-%d %H:%M:%S' $((sec+offset)) || return 1
  strftime -s end '%Y-%m-%d %H:%M:%S' "$sec" || return 1
  printf '%s.%03d|%s.%03d\n' "$cutoff" "$ms" "$end" "$ms"
}

recovery_observe() {
  local device="$1" main="$2" daemon="$3" main_birth born evidence clock cutoff end prior last dispatch _label
  local LC_ALL=C
  local phase role pid birth window_start window_end
  for phase in before after; do
    for role in main daemon; do
      if [[ "$role" == main ]]; then pid="$main"; else pid="$daemon"; fi
      if ! birth=$(vendor_birth_utc "$pid" "$phase" "$role"); then
        case "$birth" in
          invalidPID|psFailed|empty|multipleRows|unexpectedFormat|dateRejected|calendarMismatch) ;;
          *) birth=unknown ;;
        esac
        print 'Recovery evidence=identityUnconfirmed'
        print "Recovery birth=$role.$phase.$birth"
        return 5
      fi
      if [[ "$phase" == before ]]; then
        if [[ "$role" == main ]]; then main_birth="$birth"; else born="$birth"; fi
      elif [[ ( "$role" == main && "$birth" != "$main_birth" ) || ( "$role" == daemon && "$birth" != "$born" ) ]]; then
        print 'Recovery evidence=identityUnconfirmed'
        print "Recovery birth=$role.after.changed"
        return 5
      fi
    done
    if [[ "$phase" == before ]]; then
      if [[ "$4" == --observe-switch-60s ]]; then
        clock=$(observation_clock 60) || return 6
        IFS='|' read -r window_end window_start <<< "$clock"
        [[ "$window_start" > "$born" && "$window_start" > "$main_birth" && "$window_end" > "$window_start" ]] || return 6
        print 'SWITCH_OBSERVATION_READY seconds=60'
        sleep 60 || return 8
        print 'SWITCH_OBSERVATION_ENDED'
        recovery_guard "$device" "$main" "$daemon" || return 5
        clock=$(observation_clock) || return 6
        IFS='|' read -r cutoff end <<< "$clock"
        if [[ "$end" < "$window_end" || "$cutoff" > "$window_end" ]]; then
          print 'Recovery evidence=historyUncertain'
          return 6
        fi
        evidence=$(vendor_switch_summary "$main" "$daemon" "$window_start" "$window_end") || evidence=logUnavailable
      else
        evidence=$(vendor_history "$daemon" "$born") || evidence=logUnavailable
      fi
      recovery_guard "$device" "$main" "$daemon" || return 5
    fi
  done
  if [[ "$4" == --observe-switch-60s ]]; then
    if [[ "$evidence" == "Switch counts "* ]]; then
      print -r -- "$evidence"
      return 16
    fi
    print 'Recovery evidence=logUnavailable'
    return 6
  fi
  case "$evidence" in
    loginPair\|*)
      clock=$(observation_clock) || return 6
      IFS='|' read -r cutoff end <<< "$clock"
      IFS='|' read -r _label prior last dispatch <<< "$evidence"
      if [[ -z "$prior" || -z "$last" || "$prior" < "$born" || "$last" > "$end" || ! "$prior" < "$last" ]]; then
        print 'Recovery evidence=historyUncertain'
        return 6
      fi
      if [[ -n "$dispatch" && ( "$dispatch" < "$born" || "$dispatch" > "$end" ) ]]; then
        print 'Recovery evidence=historyUncertain'
        return 6
      fi
      if [[ "$prior" < "$cutoff" ]]; then
        if [[ -n "$dispatch" && ! "$dispatch" < "$cutoff" ]]; then
          print 'Recovery evidence=recentReplyDispatch'
          return 15
        fi
        print 'Recovery evidence=sessionHistoryOnly'
        return 14
      fi
      print 'Recovery evidence=loginAndHeartbeat'
      return 0 ;;
    firstHeartbeatStalled) print 'Recovery evidence=firstHeartbeatStalled'; return 7 ;;
    noOpenEvidence) print 'Recovery evidence=usbOnly'; return 6 ;;
    waitingFirstHeartbeat|loginUnconfirmed|heartbeatUnconfirmed|disconnected|historyUncertain|logUnavailable)
      print "Recovery evidence=$evidence"; return 6 ;;
    *) print 'Recovery evidence=insufficient'; return 6 ;;
  esac
}
