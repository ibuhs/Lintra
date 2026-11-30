#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-or-later
set -eu
export LC_ALL=C

fail() {
    printf '%s\n' "$*" >&2
    exit 1
}

start_worker() {
    if [ -d /run/systemd/system ]; then
        systemd-run --quiet --collect --unit="lintra-rename-$receipt" "$@"
    elif [ "$(uname -s)" = FreeBSD ]; then
        daemon -f "$@"
    else
        shell=$1
        shift
        start-stop-daemon --start --background --make-pidfile --pidfile "$work/worker.pid" --exec "$shell" -- "$@"
    fi
}

finish_worker() {
    status=$1
    attempts=0
    # The login service can revoke existing terminal handles as it starts a new session.
    while ! { cat "$work/output"; printf '\nUBUNTUIOS_RENAME_%s=%d\n' "$receipt" "$status"; } >"$console" 2>&1; do
        attempts=$((attempts + 1))
        [ "$attempts" -lt 3 ] || break
        sleep 1
    done
    if [ -n "$sudoers_update" ]; then rm -f "$sudoers_update"; fi
    rm -f "$0" "$work/output" "$work/worker.pid"
    rmdir "$work"
}

[ "$(id -u)" -eq 0 ] || fail "Administrator access is required."
mode=$1 old=$2 new=$3 receipt=$4
for name in "$old" "$new"; do
    case "$name" in root|[!a-z]*|*[!a-z0-9_-]*|'') fail "Invalid guest username."; esac
    [ "${#name}" -le 20 ] || fail "Invalid guest username."
done
[ "$old" != "$new" ] || fail "Use a different username."

if [ "$mode" = worker ]; then
    console=$5
    work=${0%/*}
    sudoers_update=
    trap 'finish_worker "$?"' EXIT
    exec >"$work/output" 2>&1
fi

uid=$(awk -F: -v name="$old" '$1 == name { print $3; exit }' /etc/passwd)
[ -n "$uid" ] && [ "$uid" -ge 1000 ] && [ "$uid" -lt 65534 ] ||
    fail "Could not find the local guest account $old."
if id "$new" >/dev/null 2>&1; then fail "The username $new is already in use."; fi

if [ "$mode" = queue ]; then
    console=$5
    case "$console" in /dev/tty[A-Za-z0-9]*) ;; *) fail "Run this from the guest’s local console.";; esac
    [ -c "$console" ] || fail "Could not open the guest’s local console."
    if [ -f /etc/alpine-release ] && ! apk info -e shadow procps-ng >/dev/null 2>&1; then
        community=$(sed -n 's|^\(https\{0,1\}://[^[:space:]]*/\)main[[:space:]]*$|\1community|p' /etc/apk/repositories | head -n 1)
        [ -n "$community" ] || fail "Enable the Alpine community repository for this release and retry."
        apk --repository "$community" add shadow procps-ng
    fi
    if [ "$(uname -s)" = Linux ]; then
        command -v usermod >/dev/null 2>&1 || fail "This guest needs the usermod utility."
    fi
    work=$(mktemp -d /tmp/lintra-rename.XXXXXX)
    if ! cp "$0" "$work/rename.sh"; then rmdir "$work"; exit 1; fi
    if ! start_worker /bin/sh "$work/rename.sh" worker "$old" "$new" "$receipt" "$console"; then
        rm -f "$work/rename.sh"
        rmdir "$work"
        fail "Could not start the account rename."
    fi
    printf 'Sign out of %s in every session. Enter exit after the shell prompt returns. Lintra will wait up to two minutes.\n' "$old"
    printf 'Your password and home folder will carry over to %s.\n' "$new"
    exit 0
fi
[ "$mode" = worker ] || fail "Unsupported account operation."

waited=0
while :; do
    processes=0
    pgrep -u "$uid" >/dev/null || processes=$?
    [ "$processes" -le 1 ] || fail "Could not check active guest sessions."
    [ "$processes" -eq 0 ] || break
    [ "$waited" -lt 120 ] || fail "The account is still signed in. Sign out of its desktop and console sessions, then retry."
    sleep 2
    waited=$((waited + 2))
done
if id "$new" >/dev/null 2>&1; then fail "The username $new is already in use."; fi
[ "$(id -u "$old" 2>/dev/null)" = "$uid" ] || fail "The guest account has changed. Check the username and retry."

if [ "$(uname -s)" = FreeBSD ]; then
    pw usermod "$old" -l "$new"
else
    # Cloud-init grants some cloud accounts sudo through a username-specific rule.
    sudoers=/etc/sudoers.d/90-cloud-init-users
    if [ -f "$sudoers" ] && grep -Eq "^[[:blank:]]*$old[[:blank:]]" "$sudoers"; then
        sudoers_update=$(mktemp /etc/sudoers.d/.lintra-rename.XXXXXX)
        sed -E "s/^([[:blank:]]*)$old([[:blank:]])/\1$new\2/" "$sudoers" >"$sudoers_update"
        chmod 0440 "$sudoers_update"
        if command -v visudo >/dev/null 2>&1; then visudo -cf "$sudoers_update"; fi
    fi
    usermod -l "$new" "$old"
    if [ -n "$sudoers_update" ] && ! mv -f "$sudoers_update" "$sudoers"; then
        usermod -l "$old" "$new"
        fail "Could not update the guest’s sudo configuration."
    fi
fi
printf 'Account renamed to %s. Sign in with your existing password.\n' "$new"
