#!/bin/sh
# Tests the PR's MPDN functions on a real modem and ends on the original rule.
# usage: modem-test.sh <patched profile_mgr.sh> <expected target MAC> dry|live
# dry only reads. live must be started detached (setsid), not tied to an SSH session.
LIB=$1; MAC=$2; MODE=$3; HOLD=${HOLD:-40}; W=${W:-/tmp/mpdn-test}
mkdir -p "$W"; trap '' HUP INT TERM PIPE
mask(){ sed -E 's/([0-9A-Fa-f]{2}:){5}[0-9A-Fa-f]{2}/<MAC>/g; s/([0-9]{1,3}\.){3}[0-9]{1,3}/<IP>/g; s/([0-9A-Fa-f]{1,4}:){3,}[0-9A-Fa-f:]*/<IPv6>/g'; }
say(){ echo "$(date +%T) $*" | mask; }
qlog_info(){ say "INFO $*"; }; qlog_warn(){ say "WARN $*"; }; qlog_error(){ say "ERROR $*"; }
sed -n '/^mpdn_[a-z0-9_]*() {/,/^}/p' "$LIB" >"$W/f.sh"
[ "$(grep -c '^mpdn_.*() {' "$W/f.sh")" = 6 ] || { say "ABORT: expected 6 functions"; exit 1; }
. "$W/f.sh"
# every AT command goes through here: raw reply and start/end (uptime seconds) to $W/raw
: >"$W/raw"
qcmd(){ local a b o c; a=$(cut -d' ' -f1 /proc/uptime); o=$(command qcmd "$1" 2>&1); c=$?; b=$(cut -d' ' -f1 /proc/uptime)
  printf '%s-%s rc=%s %s => %s\n' "$a" "$b" "$c" "$1" "$(printf '%s' "$o" | tr -s '\r\n' '  ')" >>"$W/raw"; printf '%s\n' "$o"; return $c; }
raw(){ say "RAW $1:"; mask <"$W/raw"; : >"$W/raw"; }
state(){ qcmd 'AT+CGACT?' >/dev/null; qcmd 'AT+QMAP="WWAN"' >/dev/null; }
low(){ printf '%s' "$1" | tr A-F a-f; }
core(){ mpdn_read_rule0 | cut -d, -f1-4; }
[ "$(core)" = "1,0,1,1" ] || { say "ABORT: rule 0 is not Ethernet passthrough on context 1"; exit 1; }
[ "$(mpdn_get_active_pdp)" = 1 ] || { say "ABORT: data is not on context 1"; exit 1; }
FOUND=$(mpdn_get_ippt_mac) || { say "ABORT: saved MAC not found"; exit 1; }
[ "$(low "$FOUND")" = "$(low "$MAC")" ] || { say "ABORT: saved MAC is not the expected one"; exit 1; }
ORIG="1,0,1,1,\"$FOUND\""
if [ "$MODE" != live ]; then
  RAW=$(qcmd 'AT+QMAP="MPDN_rule"' 2>/dev/null); : >"$W/sent"
  qcmd(){ case "$1" in 'AT+QMAP="MPDN_rule"') printf '%s\n' "$RAW";; *) echo "$1" >>"$W/sent"; echo OK;; esac; }
  mpdn_set_rule0 3; mask <"$W/sent"
  [ "$(cat "$W/sent")" = "AT+QMAP=\"MPDN_rule\",0
AT+QMAP=\"MPDN_rule\",0,3,0,1,1,\"$FOUND\"" ] && { say "DRY OK"; exit 0; }
  say "DRY FAILED: do not run live"; exit 1
fi
show(){ say "$1: rule0=$(mpdn_read_rule0) pdp=$(mpdn_get_active_pdp) saved_mac_same=$([ "$(mpdn_get_ippt_mac)" = "$FOUND" ] && echo yes || echo NO)"; }
show start; : >"$W/raw"; state
mpdn_apply_verizon; rc=$?; state; say "mpdn_apply_verizon rc=$rc"; raw apply
[ "$(core)" = "3,0,1,1" ] && say "PASS rule on 3 with passthrough" || say "FAIL rule on 3"
n=0; while [ $n -lt "$HOLD" ]; do sleep 10; n=$((n+10)); show "after ${n}s"; done
: >"$W/raw"; state; mpdn_revert_to_default; rc=$?; state; say "mpdn_revert_to_default rc=$rc"; raw revert
[ "$(core)" = "1,0,1,1" ] && say "PASS rule on 1 with passthrough" || say "FAIL rule on 1"
# safety net: put the original rule back, then at least a plain one
i=0; while [ "$(core)" != "1,0,1,1" ] && [ $i -lt 5 ]; do i=$((i+1)); say "restoring original, try $i"
  qcmd 'AT+QMAP="MPDN_rule",0' >/dev/null 2>&1; qcmd "AT+QMAP=\"MPDN_rule\",0,$ORIG" >/dev/null 2>&1; sleep 2; done
case "$(core)" in [1-9]*) ;; *) qcmd 'AT+QMAP="MPDN_rule",0,1,0,0,1' >/dev/null 2>&1; sleep 2;; esac
show end; raw "end (includes any restore)"
case "$(core)" in 1,0,1,1) say "END OK";; [1-9]*) say "END: a rule is set, but NOT the original";;
 *) say "END BAD: rule 0 is empty or unreadable. DO NOT RESTART OR POWER CYCLE THE MODEM";; esac
