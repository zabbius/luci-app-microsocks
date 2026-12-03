#!/usr/bin/env bash
#
# Test harness for luci-app-microsocks/root/etc/init.d/microsocks-app.
#
# The init script is exercised with real shell semantics: the shebang is
# stripped, the body is sourced into a per-case subshell that provides stub
# implementations of the rc.common environment:
#
#   - the /lib/functions.sh config_* helpers, backed by a UCI-syntax
#     fixture parser that mirrors the real CONFIG_<section>_<option>
#     variable model, including get_bool's word spellings
#     (1|on|true|yes|enabled / 0|off|false|no|disabled, else default) and
#     config_list_foreach's ITEMn/LENGTH lists;
#   - the procd_* family, recording every call into a transcript:
#       I <name>          procd_open_instance
#       C <token>         procd_set_param command <token...>   (per token)
#       A <token>         procd_append_param command <token...>
#       P <name> [value]  procd_set_param <name> <value...>
#       G <config>        procd_add_reload_trigger
#       STOP              the stop() stub
#
# Assertions check the exact argv tokens of every opened instance against
# the UCI -> argv mapping contract (specs/contracts/uci-argv-mapping.md).
# Host-only: no OpenWrt build, no qemu, no root.

REPO="$(cd "$(dirname "$0")/.." && pwd)"
INIT="$REPO/luci-app-microsocks/root/etc/init.d/microsocks-app"

[ -f "$INIT" ] || { echo "FATAL: init script not found: $INIT" >&2; exit 2; }

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

TR="$WORK/transcript"
FIXDIR="$WORK/fixtures"
mkdir -p "$FIXDIR"

PASS=0
FAIL=0
say() { printf '%s\n' "$*"; }
ok()  { PASS=$((PASS + 1)); say "  ok - $1"; }
bad() {
	FAIL=$((FAIL + 1))
	say "  FAIL - $1"
	local n
	for n in "${@:2}"; do say "    $n"; done
}
assert_eq() { # desc got want
	if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "got:  [$2]" "want: [$3]"; fi
}
assert_has() { # desc haystack needle
	case "$2" in
	*"$3"*) ok "$1" ;;
	*) bad "$1" "missing: [$3]" "in: [$(printf '%s' "$2" | head -c 300)]" ;;
	esac
}
assert_lacks() { # desc haystack needle
	case "$2" in
	*"$3"*) bad "$1" "unexpected: [$3]" ;;
	*) ok "$1" ;;
	esac
}

# ------------------------------------------------------------- stub lib ---
# Written once, sourced by every per-case subshell. Plain POSIX sh; all
# state is per-subshell, so cases cannot leak into each other.
cat > "$WORK/stubs.sh" <<'STUBS'

config_load() {
	unset CONFIG_SECTIONS
	[ -n "$UCI_FIXTURE" ] && [ -f "$UCI_FIXTURE" ] || return 0

	awk -v Q="'" '
		/^[ \t]*#/  { next }
		/^[ \t]*$/  { next }
		{
			line = $0
			sub(/^[ \t]+/, "", line)
			if (line ~ /^config[ \t]/) {
				sub(/^config[ \t]+/, "", line)
				if (match(line, Q "[^" Q "]*" Q)) {
					type = substr(line, 1, RSTART - 1)
					gsub(/[ \t]+/, "", type)
					sid = substr(line, RSTART + 1, RLENGTH - 2)
				}
				else {
					split(line, f, /[ \t]+/)
					type = f[1]
					anon[type]++
					sid = type anon[type]
				}
				COUNT++
				ORDER[COUNT] = sid
				print "CONFIG_" sid "_TYPE=" sq(type)
				next
			}
			sid = ORDER[COUNT]
			if (line ~ /^option[ \t]/) {
				sub(/^option[ \t]+/, "", line)
				if (match(line, Q "[^" Q "]*" Q)) {
					opt = substr(line, 1, RSTART - 1)
					sub(/[ \t]+$/, "", opt)
					val = substr(line, RSTART + 1, RLENGTH - 2)
				}
				else {
					split(line, f, /[ \t]+/)
					opt = f[1]
					val = f[2]
				}
				print "CONFIG_" sid "_" opt "=" sq(val)
			}
			else if (line ~ /^list[ \t]/) {
				sub(/^list[ \t]+/, "", line)
				if (!match(line, Q "[^" Q "]*" Q))
					next
				opt = substr(line, 1, RSTART - 1)
				sub(/[ \t]+$/, "", opt)
				item = substr(line, RSTART + 1, RLENGTH - 2)
				k = sid "_" opt
				LEN[k]++
				print "CONFIG_" k "_LENGTH=" LEN[k]
				print "CONFIG_" k "_ITEM" LEN[k] "=" sq(item)
			}
		}
		function sq(s) { gsub(Q, Q "\\" Q, s); return Q s Q }
		END {
			out = ""
			for (i = 1; i <= COUNT; i++)
				out = out (i > 1 ? " " : "") ORDER[i]
			print "CONFIG_SECTIONS=" sq(out)
		}
	' "$UCI_FIXTURE" > "$UCI_PARSED"
	. "$UCI_PARSED"
}

config_get() {
	eval "${1}=\${CONFIG_${2}_${3}:-${4}}"
}

get_bool() {
	case "$1" in
		1|on|true|yes|enabled) echo 1 ;;
		0|off|false|no|disabled) echo 0 ;;
		*) echo "${2:-0}" ;;
	esac
}

config_get_bool() {
	local _tmp
	config_get _tmp "$2" "$3" "${4:-0}"
	eval "${1}=\$(get_bool \"\$_tmp\" \"${4:-0}\")"
}

config_foreach() {
	local fn="$1" type="$2" section cfgtype
	[ -z "$CONFIG_SECTIONS" ] && return 0
	for section in $CONFIG_SECTIONS; do
		eval "cfgtype=\${CONFIG_${section}_TYPE:-}"
		[ -n "$type" ] && [ "x$cfgtype" != "x$type" ] && continue
		eval "$fn \"\$section\""
	done
	return 0
}

config_list_foreach() {
	local section="$1" opt="$2" fn="$3" val len c=1
	eval "len=\${CONFIG_${section}_${opt}_LENGTH:-}"
	[ -z "$len" ] && return 0
	while [ "$c" -le "$len" ]; do
		eval "val=\${CONFIG_${section}_${opt}_ITEM${c}}"
		eval "$fn \"\$val\""
		c=$((c + 1))
	done
	return 0
}

# procd stubs: append to the transcript, one record per line
t() { printf '%s\n' "$*" >> "$TR"; }
procd_open_instance()        { t "I $1"; }
procd_set_param() {
	local name="$1"
	shift
	if [ "$name" = "command" ]; then
		local x
		for x in "$@"; do t "C $x"; done
	else
		t "P $name${*:+ $*}"
	fi
}
procd_append_param() {
	local name="$1"
	shift
	if [ "$name" = "command" ]; then
		local x
		for x in "$@"; do t "A $x"; done
	else
		t "X $name${*:+ $*}"
	fi
}
procd_close_instance()       { :; }
procd_add_reload_trigger()   { t "G $1"; }

stop()  { t "STOP"; }
start() { start_service "$@"; }

STUBS

sed '1d' "$INIT" > "$WORK/init-body.sh" || exit 2

# run <action> [fixture]: per-case subshell; nothing leaks between cases
run() {
	: > "$TR"
	local rc=0 action="$1"

	if [ -n "${2:-}" ]; then
		export UCI_FIXTURE="$2"
	else
		unset UCI_FIXTURE
	fi
	export UCI_PARSED="$WORK/parsed.env"

	(
		. "$WORK/stubs.sh"
		. "$WORK/init-body.sh"
		"$action"
	) || rc=$?

	# report the subshell status through a well-known file for assertions
	echo "$rc" > "$WORK/rc"
}

rc() { cat "$WORK/rc"; }

# transcript views
instance_block() { # <name>: every transcript line of one instance, in order
	awk -v inst="$1" '
		$1 == "I" { on = ($2 == inst) }
		on        { print }
	' "$TR"
}
instance_tokens() { # <name>: argv tokens, one verbatim token per line
	instance_block "$1" | awk '$1 == "C" || $1 == "A" { print substr($0, 3) }'
}
instance_argv() { # <name>: argv tokens, space-joined (space-free tokens only)
	instance_tokens "$1" | tr '\n' ' ' | sed 's/ $//'
}

# ------------------------------------------------------------ fixtures ---
f_factory="$REPO/luci-app-microsocks/root/etc/config/microsocks-app"

f_lan="$FIXDIR/lan.uc"
cat > "$f_lan" <<'EOF'
config instance 'lan'
	option enabled '1'
	option listenip '192.168.1.1'
	option port '9050'
	option user 'alice'
	option password 's3cret'
	option auth_once '1'
	list whitelist '192.168.1.23'
EOF

f_three="$FIXDIR/three.uc"
cat > "$f_three" <<'EOF'
config instance 'alpha'
	option enabled '1'
	option port '9001'

config instance 'beta'
	option enabled '0'
	option port '9002'

config instance 'gamma'
	option enabled '1'
	option port '9003'
EOF

f_timeout="$FIXDIR/timeout.uc"
cat > "$f_timeout" <<'EOF'
config instance 't60'
	option enabled '1'
	option timeout '60'

config instance 't0'
	option enabled '1'
	option timeout '0'

config instance 'tnone'
	option enabled '1'
EOF

f_wl="$FIXDIR/whitelist.uc"
cat > "$f_wl" <<'EOF'
config instance 'wl'
	option enabled '1'
	list whitelist '192.168.1.23'
	list whitelist '10.0.0.2'
	list whitelist 'fd00::5'

config instance 'wl0'
	option enabled '1'
	list whitelist

config instance 'wlx'
	option enabled '1'
EOF

f_solo="$FIXDIR/solo.uc"
cat > "$f_solo" <<'EOF'
config instance 'solo'
	option enabled '1'
	option port '7000'
EOF

f_bool="$FIXDIR/boolwords.uc"
cat > "$f_bool" <<'EOF'
config instance 'wordy'
	option enabled 'true'

config instance 'junk'
	option enabled 'maybe'

config instance 'offword'
	option enabled 'off'
EOF

f_spaced="$FIXDIR/spaced.uc"
cat > "$f_spaced" <<'EOF'
config instance 'spaced'
	option enabled '1'
	option user 'al ice'
	option password 'p@ss word'
EOF

f_full="$FIXDIR/full.uc"
cat > "$f_full" <<'EOF'
config instance 'full'
	option enabled '1'
	option listenip '10.0.0.1'
	option port '8080'
	option bindaddr '10.0.0.1'
	option user 'u1'
	option password 'p1'
	option auth_once '1'
	option quiet '1'
	option timeout '120'
	list whitelist '10.0.0.9'
EOF

f_empty="$FIXDIR/emptyvals.uc"
cat > "$f_empty" <<'EOF'
config instance 'emptyport'
	option enabled '1'
	option port ''

config instance 'quiet0'
	option enabled '1'
	option quiet '0'
	option auth_once '0'
EOF

# ============================================================ test cases ==
say "init script: $INIT"

say "T1: factory config (one disabled example section)"
run start_service "$f_factory"
assert_eq "exit status" "$(rc)" "0"
assert_eq "no instance opened, nothing emitted" "$(cat "$TR")" ""

say "T2: contract example section 'lan'"
run start_service "$f_lan"
assert_eq "exit status" "$(rc)" "0"
assert_eq "instance name = section name" \
	"$(awk '$1 == "I" { print $2 }' "$TR")" "lan"
assert_eq "canonical argv (uci-argv-mapping.md Example)" \
	"$(instance_argv lan)" \
	"/usr/bin/microsocks -p 9050 -i 192.168.1.1 -u alice -P s3cret -1 -w 192.168.1.23"
assert_has "runs as user microsocks"  "$(instance_block lan)" "P user microsocks"
assert_has "runs as group microsocks" "$(instance_block lan)" "P group microsocks"
assert_has "respawn"                  "$(instance_block lan)" "P respawn"
assert_has "stderr 1"                 "$(instance_block lan)" "P stderr 1"
assert_lacks "no stdout forwarding"   "$(instance_block lan)" "P stdout"

say "T3: three sections, middle disabled - order, isolation, fixed params"
run start_service "$f_three"
assert_eq "instances in UCI file order, disabled skipped" \
	"$(awk '$1 == "I" { printf "%s%s", sep, $2; sep = " " } END { print "" }' "$TR")" \
	"alpha gamma"
assert_has "alpha bound to 9001" "$(instance_argv alpha)" "-p 9001"
assert_has "gamma bound to 9003" "$(instance_argv gamma)" "-p 9003"
assert_lacks "no instance for the disabled section" "$(cat "$TR")" "I beta"
for inst in alpha gamma; do
	assert_has "$inst: user"     "$(instance_block "$inst")" "P user microsocks"
	assert_has "$inst: group"    "$(instance_block "$inst")" "P group microsocks"
	assert_has "$inst: respawn"  "$(instance_block "$inst")" "P respawn"
	assert_has "$inst: stderr"   "$(instance_block "$inst")" "P stderr 1"
	assert_lacks "$inst: stdout" "$(instance_block "$inst")" "P stdout"
done

say "T4: timeout emission - set, '0', unset"
run start_service "$f_timeout"
assert_has "timeout 60 emitted as -t 60"      "$(instance_argv t60)"   "-t 60"
assert_lacks "timeout '0' omits the flag"     "$(instance_argv t0)"    "A -t"
assert_lacks "unset timeout omits the flag"   "$(instance_argv tnone)" "A -t"

say "T5/T6: whitelist - one comma-joined token in stored order; empty list"
run start_service "$f_wl"
assert_eq "three entries join into one -w token, stored order" \
	"$(instance_argv wl)" \
	"/usr/bin/microsocks -w 192.168.1.23,10.0.0.2,fd00::5"
assert_lacks "empty list omits -w"       "$(instance_argv wl0)" "A -w"
assert_lacks "absent list omits -w"      "$(instance_argv wlx)" "A -w"

say "T7: reload_service = stop + start; reload trigger"
run reload_service "$f_solo"
assert_eq "STOP precedes the (re)start" "$(head -n 1 "$TR")" "STOP"
assert_has "instance recreated after stop" "$(instance_argv solo)" "-p 7000"
run service_triggers "$f_solo"
assert_eq "trigger on the app config" "$(cat "$TR")" "G microsocks-app"

say "T8: missing config file - zero instances, clean exit"
run start_service
assert_eq "exit status" "$(rc)" "0"
assert_eq "empty transcript" "$(cat "$TR")" ""

say "T9: boolean word spellings (get_bool semantics of /lib/functions.sh)"
run start_service "$f_bool"
assert_has "'true' enables the section (get_bool word spelling)" \
	"$(cat "$TR")" "I wordy"
assert_lacks "'maybe' falls back to default 0, skipped" \
	"$(cat "$TR")" "I junk"
assert_lacks "'off' disables the section" "$(cat "$TR")" "I offword"

say "T10: values with spaces stay single argv tokens"
run start_service "$f_spaced"
assert_eq "each option value is exactly one token" \
	"$(instance_tokens spaced | tr '\n' '|')" \
	"/usr/bin/microsocks|-u|al ice|-P|p@ss word|"

say "T11: canonical assembly order with every option set"
run start_service "$f_full"
assert_eq "fixed canonical order: -p -i -b -u -P -1 -q -t -w" \
	"$(instance_argv full)" \
	"/usr/bin/microsocks -p 8080 -i 10.0.0.1 -b 10.0.0.1 -u u1 -P p1 -1 -q -t 120 -w 10.0.0.9"

say "T12: empty value vs unset - both omit the flag"
run start_service "$f_empty"
assert_lacks "empty port omits -p (binary default 1080)" \
	"$(instance_argv emptyport)" "A -p"
assert_lacks "quiet '0' omits -q"     "$(instance_argv quiet0)" "A -q"
assert_lacks "auth_once '0' omits -1" "$(instance_argv quiet0)" "A -1"

# ==========================================================================
say ""
say "$PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
