#!/bin/bash
# Tests for heeler-kit on a Mac that already runs it. Never signs anything in, never touches the
# live LaunchAgent, its state or the Heeler plugin: the fresh-install path runs under a test label
# and a temp state dir, stops at the sign-in link, then uninstalls with --keep-plugin.
# Usage: bash test.sh
# shellcheck disable=SC2016  # t evals its condition strings, so many are single-quoted on purpose
set -u
cd "$(dirname "$0")" || exit 1
KIT=./heeler-kit
fail=0; n=0
t() { # $1 = name, $2 = condition (shell), run in a subshell
  n=$((n + 1))
  if ( eval "$2" ) >/dev/null 2>&1; then printf 'ok   %s\n' "$1"; else printf 'FAIL %s\n' "$1"; fail=$((fail + 1)); fi
}

t "syntax (bash 3.2)" "/bin/bash -n $KIT"
t "help lists every command" "$KIT help | grep -q harden-ssh && $KIT help | grep -q keep-plugin"
t "unknown command exits 1" "! $KIT bogus"

# KIT_VERSION follows the release tags: X.Y.Z, never behind the newest vX.Y.Z tag, and equal to a tag on the commit
# under test (so a release commit can't keep the old number). Skipped where there are no tags (a copy, not a clone).
kit_v=$(sed -n 's/^KIT_VERSION="\(.*\)"$/\1/p' "$KIT")
semsort() { sort -t. -k1,1n -k2,2n -k3,3n; }
t "version is X.Y.Z and is what 'version' prints" "printf '%s' '$kit_v' | grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+$' && $KIT version | grep -q '^heeler-kit $kit_v '"
newest=$(git tag -l 'v[0-9]*.[0-9]*.[0-9]*' 2>/dev/null | sed 's/^v//' | semsort | tail -1)
if [ -n "$newest" ]; then
  t "version $kit_v isn't behind the newest tag (v$newest)" "[ \"\$(printf '%s\n%s\n' '$newest' '$kit_v' | semsort | tail -1)\" = '$kit_v' ]"
  head_tag=$(git tag -l 'v[0-9]*.[0-9]*.[0-9]*' --points-at HEAD | sed 's/^v//' | semsort | tail -1)
  if [ -n "$head_tag" ]; then
    t "version matches the tag on this commit (v$head_tag)" "[ '$kit_v' = '$head_tag' ]"
  fi
else
  echo "skip version-vs-tag checks: no release tags here"
fi
t "status runs" "$KIT status"
# 2026-11-21: a `grep && printf` loop ending made set -e stop status silently halfway. status must reach
# its last section (the paired-device lines) on this Mac.
t "status runs to the end" "$KIT status | grep -Eq 'Heeler notifications on|no device gets Heeler notifications'"
if [ -S "$HOME/.local/share/heeler-tailscale/tailscaled.socket" ]; then
  t "status flags a tailscaled older than the installed one" "HEELER_KIT_DAEMON_VERSION=0.0.1 $KIT status | grep -q 'tailscaled is running 0.0.1, the installed one is'"
  t "status is quiet when they match" "! HEELER_KIT_DAEMON_VERSION=\"\$(\"\$(brew --prefix tailscale)/bin/tailscale\" version | head -1)\" $KIT status | grep -q 'tailscaled is running'"
fi

# Remote Login access, with the lookup replaced by HEELER_KIT_SSH_ALLOWED.
me=$(id -un)
t "access: only me is ok" "HEELER_KIT_SSH_ALLOWED='$me' $KIT __access | grep -q 'allows only $me'"
t "access: another account warns and names it" "HEELER_KIT_SSH_ALLOWED='$me otheruser' $KIT __access | grep -q '\[!!\].*also lets in: otheruser'"
t "access: me missing warns" "HEELER_KIT_SSH_ALLOWED='otheruser' $KIT __access | grep -q \"doesn't allow $me\""
t "access: nobody allowed warns" "HEELER_KIT_SSH_ALLOWED='' $KIT __access | grep -q \"doesn't allow $me\""
t "access: live lookup completes" "$KIT __access | grep -Eq '\[ok\]|\[!!\]'"

# Heeler plugin line against the latest commit on its branch, with plugins.json and the branch tip faked.
pj=$(mktemp); a=1111111111111111111111111111111111111111; b=2222222222222222222222222222222222222222
printf '[{"plugin_id":"heeler","source":{"requested_ref":"plugin","resolved_commit":"%s"}}]' "$a" > "$pj"
t "plugin: latest is ok" "HEELER_KIT_PLUGINS='$pj' HEELER_KIT_PLUGIN_TIP='$a' $KIT __plugin | grep -q '\[ok\].*1111111 (latest on plugin)'"
t "plugin: behind is flagged with the fix" "HEELER_KIT_PLUGINS='$pj' HEELER_KIT_PLUGIN_TIP='$b' $KIT __plugin | grep -q '\[!!\].*1111111, not the latest on plugin (2222222): heeler-kit install'"
t "plugin: offline says so without failing" "HEELER_KIT_PLUGINS='$pj' HEELER_KIT_PLUGIN_TIP='' $KIT __plugin | grep -q '\[--\].*1111111 (couldn.t reach GitHub'"
t "plugin: not installed" "HEELER_KIT_PLUGINS=/nonexistent HEELER_KIT_PLUGIN_TIP='$a' $KIT __plugin | grep -q '\[--\] *Heeler plugin not installed'"
t "plugin: a full commit in HEELER_REF is its own tip (no network)" "HEELER_KIT_PLUGINS='$pj' HEELER_REF='$a' $KIT __plugin | grep -q '\[ok\].*(latest on $a)'"
rm -f "$pj"
if git ls-remote --exit-code https://github.com/ZingerLittleBee/Heeler.git refs/heads/plugin >/dev/null 2>&1; then
  t "plugin: live branch tip lookup returns a commit" "$KIT __plugin | grep -Eq '\[(ok|!!)\] *Heeler plugin at [0-9a-f]{7}|not installed'"
else
  echo "skip live plugin tip test: GitHub unreachable"
fi

live_running=$(launchctl print "gui/$(id -u)/dev.heeler.tailscaled" 2>/dev/null | awk '$1 == "state" { print $3; exit }')
if $KIT status 2>/dev/null | grep -q 'tailnet .*online='; then
  pol=$(mktemp)
  $KIT policy > "$pol"
  t "policy is valid JSON once comments are stripped" "sed -E 's#^[[:space:]]*//.*##' '$pol' | jq -e . "
  t "policy grants tcp:22 only" "sed -E 's#^[[:space:]]*//.*##' '$pol' | jq -e '.grants | length == 1 and .[0].ip == [\"tcp:22\"]'"
  t "policy tests deny no port 22" "sed -E 's#^[[:space:]]*//.*##' '$pol' | jq -e '(.tests[0].deny // []) | map(endswith(\":22\")) | any | not'"
  rm -f "$pol"
else
  echo "skip policy tests: this Mac isn't signed in to a tailnet"
fi

# Paired-device detection from canned lsof output (the shape of real lines, captured 2026-11-21; the addresses are made up).
lsof_sample=$(mktemp)
cat > "$lsof_sample" <<'EOF'
COMMAND     PID       USER   FD   TYPE             DEVICE SIZE/OFF NODE NAME
sshd-sess 17502 user    7u  IPv4 0xb349622b98aeb4f7      0t0  TCP 192.168.50.10:22->192.168.50.20:64071 (ESTABLISHED)
sshd-sess 17502 user    8u  IPv4 0xb349622b98aeb4f7      0t0  TCP 192.168.50.10:22->192.168.50.20:64071 (ESTABLISHED)
sshd-sess 17600 user    7u  IPv4 0xb349622b98aeb4f8      0t0  TCP 127.0.0.1:22->127.0.0.1:49329 (ESTABLISHED)
tailscale 20065 user   19u  IPv4 0x615f7fda3b6b2934      0t0  TCP 127.0.0.1:49329->127.0.0.1:22 (ESTABLISHED)
ssh       20100 user    3u  IPv4 0x615f7fda3b6b2999      0t0  TCP 192.168.50.10:50000->203.0.113.9:22 (ESTABLISHED)
sshd-sess 17700 user    7u  IPv4 0xb349622b98aeb4f9      0t0  TCP 192.168.50.10:22->198.51.100.7:40000 (ESTABLISHED)
EOF
# shellcheck disable=SC2034  # read inside t's condition string, which t evals
live_out=$(HEELER_KIT_LSOF_FILE="$lsof_sample" $KIT __live)
t "LAN session counted once despite two fd lines" "printf '%s' \"\$live_out\" | grep -qx 'local network (192.168.50.20), 1 session(s)'"
t "tailscaled loopback connection counts as the tailnet" "printf '%s' \"\$live_out\" | grep -q '^the tailnet.*, 1 session(s)'"
t "public address labelled internet" "printf '%s' \"\$live_out\" | grep -qx 'internet (198.51.100.7), 1 session(s)'"
t "outgoing ssh client ignored" "! printf '%s' \"\$live_out\" | grep -q 203.0.113.9"
t "sshd loopback side not listed" "! printf '%s' \"\$live_out\" | grep -q 127.0.0.1"
printf 'COMMAND PID USER FD TYPE DEVICE SIZE/OFF NODE NAME\n' > "$lsof_sample"
t "no sessions gives empty output" "[ -z \"\$(HEELER_KIT_LSOF_FILE='$lsof_sample' $KIT __live)\" ]"
rm -f "$lsof_sample"

# pair on a paired Mac (notifications on, or an SSH session open now): says so and opens no code (counted in the
# plugin's log).
reg=$(jq '.devices // [] | length' "$HOME/.config/herdr/plugins/config/heeler/notifications.json" 2>/dev/null || echo 0)
if [ "${reg:-0}" -gt 0 ] || [ -n "$($KIT __live 2>/dev/null)" ]; then
  pairs() { herdr plugin log list --plugin heeler --limit 50 2>/dev/null | jq '[.. | objects | select(.action_id? == "pair")] | length'; }
  before=$(pairs)
  # shellcheck disable=SC2034  # read inside t's condition string, which t evals
  pair_out=$($KIT pair 2>&1)
  sleep 1
  after=$(pairs)
  t "pair on a paired Mac says so" "printf '%s' \"\$pair_out\" | grep -q 'Already paired'"
  t "pair on a paired Mac opens no code" "[ '$before' = '$after' ]"
else
  echo "skip pair tests: no Heeler notifications and no SSH session on this Mac"
fi

# pair.json: the tailnet address goes first, everything else in the file stays (temp config dir, never the live one).
cfg=$(mktemp -d)
pc() { HEELER_KIT_PLUGIN_CFG="$cfg" $KIT __pair_config "$@"; }
t "pair.json created with the tailnet address" "pc 100.100.1.2 && jq -e '. == {addresses: [\"100.100.1.2\"]}' '$cfg/pair.json'"
t "pair.json is private (600)" "[ \"\$(stat -f %Lp '$cfg/pair.json')\" = 600 ]"
printf '{"ssh_port": 2222, "addresses": ["host.example", "100.100.1.2"], "launcher": "/usr/local/bin/herdr"}' > "$cfg/pair.json"
t "address moved first, other keys and addresses kept" "pc 100.100.1.2 && jq -e '.addresses == [\"100.100.1.2\", \"host.example\"] and .ssh_port == 2222 and .launcher == \"/usr/local/bin/herdr\"' '$cfg/pair.json'"
t "second run changes nothing" "a=\$(cat '$cfg/pair.json'); pc 100.100.1.2 && [ \"\$(cat '$cfg/pair.json')\" = \"\$a\" ]"
printf '{"addresses": ["100.90.0.9"]}' > "$cfg/pair.json"
t "an older tailnet address is kept and named" "pc 100.100.1.2 | grep -q 'also lists 100.90.0.9' && jq -e '.addresses == [\"100.100.1.2\", \"100.90.0.9\"]' '$cfg/pair.json'"
printf 'not json' > "$cfg/pair.json"
t "invalid pair.json left alone" "! pc 100.100.1.2 && [ \"\$(cat '$cfg/pair.json')\" = 'not json' ]"
printf '{"addresses": "100.100.1.2"}' > "$cfg/pair.json"
t "addresses not a list: left alone" "! pc 100.100.1.2 && jq -e '.addresses == \"100.100.1.2\"' '$cfg/pair.json'"
rm -rf "$cfg"

# Fresh install path, isolated.
export HEELER_KIT_LABEL=dev.heeler.tailscaled.kittest
export HEELER_KIT_STATE="${TMPDIR:-/tmp}/heeler-kittest-$$"
# shellcheck disable=SC2034  # read inside t's condition string, which t evals
out=$($KIT install --hostname kittest-node 2>&1); rc=$?
t "fresh install stops for sign-in (exit 3)" "[ $rc -eq 3 ]"
t "fresh install prints a sign-in link" "printf '%s' \"\$out\" | grep -q 'https://login.tailscale.com/'"
t "test LaunchAgent is running" "launchctl print gui/$(id -u)/$HEELER_KIT_LABEL"
t "state dir is private (700)" "[ \"\$(stat -f %Lp '$HEELER_KIT_STATE')\" = 700 ]"
# shellcheck disable=SC2034  # read inside t's condition string, which t evals
out2=$($KIT install --hostname kittest-node 2>&1)
pid_before=$(launchctl print "gui/$(id -u)/$HEELER_KIT_LABEL" | awk '$1 == "pid" { print $3; exit }')
# shellcheck disable=SC2034  # read inside t's condition string, which t evals
out3=$(HEELER_KIT_DAEMON_VERSION=0.0.1 $KIT install --hostname kittest-node 2>&1)
pid_after=$(launchctl print "gui/$(id -u)/$HEELER_KIT_LABEL" | awk '$1 == "pid" { print $3; exit }')
t "install restarts a tailscaled that isn't the installed version" "printf '%s' \"\$out3\" | grep -q 'tailscaled is running 0.0.1' && [ -n '$pid_after' ] && [ '$pid_before' != '$pid_after' ]"
# shellcheck disable=SC2034  # read inside t's condition string, which t evals
out4=$(HEELER_KIT_DAEMON_VERSION=0.0.1 PATH="/usr/bin:/bin:$(dirname "$(command -v brew)")" $KIT install --hostname kittest-node 2>&1)
t "install restarts a stale tailscaled even when its other checks fail" "printf '%s' \"\$out4\" | grep -q 'tailscaled is running 0.0.1' && printf '%s' \"\$out4\" | grep -q 'herdr not found'"
t "second run reuses the same link" "[ \"\$(printf '%s' \"\$out\" | grep -o 'https://login[^ ]*')\" = \"\$(printf '%s' \"\$out2\" | grep -o 'https://login[^ ]*')\" ]"
$KIT uninstall --keep-plugin >/dev/null 2>&1
t "uninstall removes the test LaunchAgent" "! launchctl print gui/$(id -u)/$HEELER_KIT_LABEL"
t "uninstall removes the test plist" "[ ! -f \"\$HOME/Library/LaunchAgents/$HEELER_KIT_LABEL.plist\" ]"
pkill -f "$HEELER_KIT_STATE/tailscaled.socket up" 2>/dev/null
rm -rf "$HEELER_KIT_STATE"
rm -f "$HOME/Library/Logs/$HEELER_KIT_LABEL.log"
unset HEELER_KIT_LABEL HEELER_KIT_STATE

t "--keep-plugin left the Heeler plugin" "jq -e '.[] | select(.plugin_id == \"heeler\")' \"\$HOME/.config/herdr/plugins.json\" || ! command -v herdr"
if [ -n "$live_running" ]; then
  t "live LaunchAgent untouched" "[ \"\$(launchctl print gui/$(id -u)/dev.heeler.tailscaled | awk '\$1 == \"state\" { print \$3; exit }')\" = '$live_running' ]"
fi

# Opt-in (restarts the live tailscaled for about a second): install right after a daemon restart must
# keep the Mac's tailnet name. 2026-11-21 it renamed the Mac by deciding on the transient Starting state.
if [ "${TEST_RESTART_LIVE:-}" = 1 ] && [ -n "$live_running" ]; then
  sock="$HOME/.local/share/heeler-tailscale/tailscaled.socket"
  name_before=$("$(brew --prefix tailscale)/bin/tailscale" --socket="$sock" status --json | jq -r .Self.HostName)
  launchctl kickstart -k "gui/$(id -u)/dev.heeler.tailscaled"
  $KIT install >/dev/null 2>&1
  name_after=$("$(brew --prefix tailscale)/bin/tailscale" --socket="$sock" status --json | jq -r .Self.HostName)
  t "install after a restart keeps the name ($name_before)" "[ '$name_before' = '$name_after' ]"
fi

# extras/ok against a throwaway pending folder, and install.sh --with-ok under a throwaway HOME.
OK=./extras/ok
okd=$(mktemp -d "${TMPDIR:-/tmp}/heeler-oktest.XXXXXX")
export PENDING_CMD_DIR="$okd/pending"
okid() { printf '%s' "$1" | shasum -a 256 | cut -c1-6; }
t "ok: syntax (bash 3.2)" "/bin/bash -n $OK"
t "ok: carries the mark install.sh checks" "grep -q '^# ok (heeler-kit extra)' $OK"
t "ok: nothing waiting at first" "$OK | grep -qx 'ok: nothing waiting'"
# shellcheck disable=SC2016  # the $(( )) is part of the saved command, expanded only when ok runs it
ok_cmd='echo ran-$((20+1))'
ok_id=$(okid "$ok_cmd")
# shellcheck disable=SC2034  # read inside t's condition strings, which t evals
ok_line=$($OK --save "$ok_cmd")
t "ok: --save prints the short line with the command" '[ "$ok_line" = "! ok $ok_id  # $ok_cmd" ]'
t "ok: folder 700, file 600" '[ "$(stat -f %Lp "$PENDING_CMD_DIR")" = 700 ] && [ "$(stat -f %Lp "$PENDING_CMD_DIR/$ok_id")" = 600 ]'
t "ok: list shows it" '$OK | grep -q "^$ok_id .*echo ran-"'
# shellcheck disable=SC2034
ok_out=$($OK "$(printf '%s' "$ok_id" | tr 'a-f' 'A-F')" 2>&1)
t "ok: runs it by id, upper case too, and shows what ran" 'printf "%s\n" "$ok_out" | grep -q "^ok: running echo ran-" && printf "%s\n" "$ok_out" | grep -qx ran-21'
t "ok: runs it only once" '! $OK "$ok_id" && $OK "$ok_id" 2>&1 | grep -q "nothing waiting"'
# shellcheck disable=SC2034
whole=$($OK --save 'echo whole-line')
t "ok: pasting the whole line works (the shell skips the # part)" 'PATH="$PWD/extras:$PATH" bash -c "${whole#! }" | grep -qx whole-line'
$OK --save 'echo safe' >/dev/null
printf 'echo changed\n' > "$PENDING_CMD_DIR/$(okid 'echo safe')"
t "ok: refuses a changed command and doesn't run it" 'out=$($OK "$(okid "echo safe")" 2>&1); [ $? -ne 0 ] && printf "%s" "$out" | grep -q "changed after it was saved" && ! printf "%s" "$out" | grep -qx changed'
$OK --save 'echo old-one' >/dev/null
touch -t "$(date -v-2d +%Y%m%d%H%M)" "$PENDING_CMD_DIR/$(okid 'echo old-one')"
t "ok: a day-old command is deleted unrun" 'out=$($OK "$(okid "echo old-one")" 2>&1); [ $? -ne 0 ] && ! printf "%s" "$out" | grep -qx old-one && [ ! -e "$PENDING_CMD_DIR/$(okid "echo old-one")" ]'
t "ok: rejects a bad id (exit 2)" '$OK zz >/dev/null 2>&1; [ $? -eq 2 ]'
t "ok: --save rejects a multi-line command" "! $OK --save \"\$(printf 'echo a\necho b')\""
printf 'echo other\n' > "$PENDING_CMD_DIR/$(okid 'echo clash')"
t "ok: --save refuses an id another command holds" '! $OK --save "echo clash" && grep -qx "echo other" "$PENDING_CMD_DIR/$(okid "echo clash")"'
unset PENDING_CMD_DIR

ih="$okd/home"
mkdir -p "$ih"
HOME="$ih" bash install.sh >/dev/null 2>&1
t "install.sh without --with-ok installs no ok" "[ ! -e '$ih/.local/bin/ok' ]"
HOME="$ih" bash install.sh --with-ok >/dev/null 2>&1; rc=$?
t "install.sh --with-ok installs ok (755)" "[ $rc -eq 0 ] && [ \"\$(stat -f %Lp '$ih/.local/bin/ok')\" = 755 ] && cmp -s $OK '$ih/.local/bin/ok'"
HOME="$ih" bash install.sh --with-ok >/dev/null 2>&1; rc=$?
t "install.sh --with-ok again replaces its own ok" "[ $rc -eq 0 ]"
printf '#!/bin/sh\necho mine\n' > "$ih/.local/bin/ok"
HOME="$ih" bash install.sh --with-ok >/dev/null 2>&1; rc=$?
t "install.sh --with-ok refuses an ok it didn't install" "[ $rc -ne 0 ] && grep -q 'echo mine' '$ih/.local/bin/ok'"
rm -rf "$okd"

# Run install.sh --with-next-steps from a copy of this folder under a throwaway HOME and Claude config dir:
# next-steps comes from GitHub at the tag install.sh pins. The real ~/.claude is only read. Needs the claude
# command and GitHub; skipped without them.
ns_source=$(sed -n "s/^NEXT_STEPS_SOURCE='\(.*\)'$/\1/p" install.sh)
ns_id=$(sed -n "s/^NEXT_STEPS_ID='\(.*\)'$/\1/p" install.sh)
ns_tag=${ns_source#*#}
ns_market=${ns_id#*@}
if command -v claude >/dev/null && git ls-remote --exit-code --tags "https://github.com/${ns_source%%#*}.git" "refs/tags/$ns_tag" >/dev/null 2>&1; then
  pk=$(mktemp -d "${TMPDIR:-/tmp}/heeler-packtest.XXXXXX")
  real_mk="$HOME/.claude/plugins/known_marketplaces.json"
  real_before=$(cksum "$real_mk" 2>/dev/null)
  mkdir -p "$pk/kit"
  cp -R heeler-kit install.sh README.md skill extras "$pk/kit/"
  kit="$pk/kit"
  t "install.sh pins owner/repo#tag" "printf '%s' '$ns_source' | grep -Eq '^[A-Za-z0-9-]+/[A-Za-z0-9._-]+#[A-Za-z0-9._-]+$'"

  mkdir -p "$pk/home/.claude"
  as_home() { HOME="$pk/home" CLAUDE_CONFIG_DIR="$pk/home/.claude" "$@"; }
  inst() { as_home bash "$kit/install.sh" "$@"; }
  ids() { as_home claude plugin list --json 2>/dev/null | jq -r '.[] | "\(.id) \(.version) \(.enabled)"'; }
  ref() { jq -r --arg m "$ns_market" '.extraKnownMarketplaces[$m].source.ref // empty' "$pk/home/.claude/settings.json" 2>/dev/null; }
  inst --bogus >/dev/null 2>&1; rc=$?
  t "install.sh rejects an unknown option" "[ $rc -ne 0 ]"
  t "a rejected run installs nothing" "[ ! -e '$pk/home/.local/bin/heeler-kit' ]"

  # An older kit's install: next-steps@heeler-kit from a folder marketplace, plus community's copy on.
  old="$pk/home/.local/share/heeler-kit/next-steps"
  mkdir -p "$old"
  git -C "$pk" clone -q --depth 1 --branch "$ns_tag" "https://github.com/${ns_source%%#*}.git" src 2>/dev/null
  cp -R "$pk/src/." "$old/" && rm -rf "$old/.git"
  jq '.name = "heeler-kit"' "$pk/src/.claude-plugin/marketplace.json" > "$old/.claude-plugin/marketplace.json"
  as_home claude plugin marketplace add "$old" >/dev/null 2>&1 && as_home claude plugin install next-steps@heeler-kit >/dev/null 2>&1
  t "old-style next-steps@heeler-kit set up for the move" "ids | grep -q '^next-steps@heeler-kit '"

  inst --with-next-steps >/dev/null 2>&1; rc=$?
  t "install.sh --with-next-steps succeeds" "[ $rc -eq 0 ]"
  t "$ns_id installed and enabled" "ids | grep -q '^$ns_id .* true$'"
  t "marketplace pinned to the tag ($ns_tag)" "[ \"\$(ref)\" = '$ns_tag' ]"
  t "old next-steps@heeler-kit removed" "! ids | grep -q '^next-steps@heeler-kit '"
  t "old heeler-kit marketplace removed" "! as_home claude plugin marketplace list --json | jq -e 'any(.[]; .name == \"heeler-kit\")'"
  t "old copy folder removed" "[ ! -e '$old' ]"
  t "only one next-steps enabled" "[ \"\$(ids | grep -c '^next-steps@.* true$')\" = 1 ]"

  # A marketplace left at another ref (say main) is moved to the tag.
  as_home claude plugin marketplace remove "$ns_market" >/dev/null 2>&1
  as_home claude plugin marketplace add "${ns_source%%#*}#main" >/dev/null 2>&1
  inst --with-next-steps >/dev/null 2>&1; rc=$?
  t "a second run succeeds and moves main to the tag" "[ $rc -eq 0 ] && [ \"\$(ref)\" = '$ns_tag' ] && ids | grep -q '^$ns_id .* true$'"
  inst >/dev/null 2>&1
  t "install.sh without the option leaves the plugin as it was" "ids | grep -q '^$ns_id .* true$'"
  t "real Claude plugin config untouched" "[ \"\$(cksum '$real_mk' 2>/dev/null)\" = '$real_before' ]"
  rm -rf "$pk"
else
  echo "skip pack and next-steps tests: no claude command, or GitHub/tag ${ns_source} not reachable"
fi

printf '\n%d tests, %d failed\n' "$n" "$fail"
[ "$fail" = 0 ]
